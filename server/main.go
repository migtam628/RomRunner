// RomRunner Server: a small self-hosted server for your own game library.
// It serves an index.json that RomRunner's "My servers" reads, downloads
// with resume, and a web page to upload and organise games.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func main() {
	roms := flag.String("roms", env("ROMRUNNER_ROMS", "./roms"), "folder with your games (system subfolders are best)")
	data := flag.String("data", env("ROMRUNNER_DATA", "./data"), "folder for users and settings")
	addr := flag.String("addr", env("ROMRUNNER_ADDR", ":8686"), "address to listen on")
	name := flag.String("name", env("ROMRUNNER_NAME", "RomRunner Server"), "name shown in the app and web page")
	maxGB, _ := strconv.ParseFloat(env("ROMRUNNER_MAX_UPLOAD_GB", "16"), 64)
	maxUpload := flag.Float64("max-upload-gb", maxGB, "largest upload accepted, in GB")
	resetAdmin := flag.String("set-password", "", "make USER an admin with the password in ROMRUNNER_PASSWORD, then exit (for a lost password)")
	version := flag.Bool("version", false, "print the version and exit")
	health := flag.Bool("healthcheck", false, "check that the server on -addr answers, for Docker's HEALTHCHECK")
	flag.Parse()

	if *health {
		host := *addr
		if strings.HasPrefix(host, ":") {
			host = "127.0.0.1" + host
		}
		c := http.Client{Timeout: 5 * time.Second}
		res, err := c.Get("http://" + host + "/healthz")
		if err != nil || res.StatusCode != 200 {
			os.Exit(1)
		}
		return
	}

	if *version {
		fmt.Println("RomRunner Server", Version)
		return
	}
	for _, d := range []string{*roms, *data} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			log.Fatalf("can't create %s: %v", d, err)
		}
	}
	os.Chmod(*data, 0o700)
	romsAbs, _ := filepath.Abs(*roms)

	auth, err := newAuth(*data)
	if err != nil {
		log.Fatalf("reading users: %v", err)
	}
	if *resetAdmin != "" {
		pw := os.Getenv("ROMRUNNER_PASSWORD")
		if pw == "" {
			log.Fatal("set ROMRUNNER_PASSWORD to the new password")
		}
		if err := auth.SetUser(*resetAdmin, pw, true); err != nil {
			log.Fatal(err)
		}
		fmt.Printf("Password set for %s (admin).\n", *resetAdmin)
		return
	}
	if !auth.HasUsers() {
		user := env("ROMRUNNER_ADMIN", "admin")
		pw := os.Getenv("ROMRUNNER_ADMIN_PASSWORD")
		generated := pw == ""
		if generated {
			pw = randomPassword()
		}
		if err := auth.SetUser(user, pw, true); err != nil {
			log.Fatalf("creating the admin: %v", err)
		}
		if generated {
			log.Printf("First run: created admin %q with password %s  (change it on the web page)", user, pw)
		} else {
			log.Printf("First run: created admin %q", user)
		}
	}

	lib := &Library{Root: romsAbs}
	srv, err := NewServer(lib, auth, *data, *name, int64(*maxUpload*(1<<30)))
	if err != nil {
		log.Fatal(err)
	}
	if games, err := lib.Games(); err == nil {
		log.Printf("Library %s: %d games", romsAbs, len(games))
	}

	hs := &http.Server{
		Addr:              *addr,
		Handler:           srv,
		ReadHeaderTimeout: 20 * time.Second,
		IdleTimeout:       2 * time.Minute,
		// No read/write timeouts: big uploads and downloads take a while.
	}
	go func() {
		log.Printf("RomRunner Server %s listening on %s", Version, *addr)
		if err := hs.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatal(err)
		}
	}()
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM)
	<-stop
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	hs.Shutdown(ctx)
}
