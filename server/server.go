package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"
)

//go:embed web
var webFS embed.FS

// Version is set at build time (-ldflags "-X main.Version=...").
var Version = "dev"

type Server struct {
	lib       *Library
	auth      *Auth
	name      string
	secret    []byte
	maxUpload int64
	mux       *http.ServeMux
}

func NewServer(lib *Library, auth *Auth, dataDir, name string, maxUpload int64) (*Server, error) {
	secret, err := loadSecret(filepath.Join(dataDir, "secret.key"))
	if err != nil {
		return nil, err
	}
	s := &Server{lib: lib, auth: auth, name: name, secret: secret, maxUpload: maxUpload, mux: http.NewServeMux()}
	s.routes()
	return s, nil
}

func loadSecret(file string) ([]byte, error) {
	if b, err := os.ReadFile(file); err == nil && len(b) >= 32 {
		return b, nil
	}
	b := make([]byte, 32)
	rand.Read(b)
	return b, os.WriteFile(file, b, 0o600)
}

func (s *Server) routes() {
	m := s.mux
	m.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "ok\n") })
	m.HandleFunc("GET /index.json", s.user(s.handleIndex))
	m.HandleFunc("GET /files/", s.user(s.handleFile))
	m.HandleFunc("HEAD /files/", s.user(s.handleFile))
	m.HandleFunc("GET /covers/{id}", s.handleCover) // signed URL, no login: image widgets can't send one
	m.HandleFunc("POST /api/login", s.handleLogin)
	m.HandleFunc("POST /api/logout", s.handleLogout)
	m.HandleFunc("GET /api/me", s.user(s.handleMe))
	m.HandleFunc("GET /api/library", s.user(s.handleLibrary))
	m.HandleFunc("GET /api/systems", s.user(s.handleSystems))
	m.HandleFunc("POST /api/upload", s.admin(s.handleUpload))
	m.HandleFunc("POST /api/move", s.admin(s.handleMove))
	m.HandleFunc("POST /api/delete", s.admin(s.handleDelete))
	m.HandleFunc("POST /api/rescan", s.admin(s.handleRescan))
	m.HandleFunc("GET /api/users", s.admin(s.handleUsers))
	m.HandleFunc("POST /api/users", s.admin(s.handleSetUser))
	m.HandleFunc("POST /api/users/delete", s.admin(s.handleDeleteUser))
	m.HandleFunc("POST /api/password", s.user(s.handlePassword))
	static, _ := fs.Sub(webFS, "web")
	files := http.FileServerFS(static)
	m.Handle("GET /", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-cache")
		files.ServeHTTP(w, r)
	}))
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h := w.Header()
	h.Set("X-Content-Type-Options", "nosniff")
	h.Set("Referrer-Policy", "same-origin")
	h.Set("X-Frame-Options", "DENY")
	h.Set("Content-Security-Policy", "default-src 'self'; img-src 'self' data: https://thumbnails.libretro.com; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'")
	// RomRunner on the web runs on another origin; let it read the index
	// and download with Basic auth (never with the page's cookie).
	if r.URL.Path == "/index.json" || strings.HasPrefix(r.URL.Path, "/files/") || strings.HasPrefix(r.URL.Path, "/covers/") {
		h.Set("Access-Control-Allow-Origin", "*")
		h.Set("Access-Control-Allow-Headers", "Authorization, Range")
		h.Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges")
		if r.Method == http.MethodOptions {
			h.Set("Access-Control-Allow-Methods", "GET, HEAD")
			w.WriteHeader(http.StatusNoContent)
			return
		}
	}
	s.mux.ServeHTTP(w, r)
}

// ---- middleware ----

type userHandler func(http.ResponseWriter, *http.Request, *User)

func (s *Server) identify(w http.ResponseWriter, r *http.Request) (*User, bool) {
	u, viaCookie, err := s.auth.Identify(r)
	if err != nil {
		if errors.Is(err, errTooMany) {
			jsonError(w, http.StatusTooManyRequests, err.Error())
			return nil, false
		}
		u = nil
	}
	if u == nil {
		// Only offer the browser's login box for app/curl paths; the web
		// page has its own sign-in form.
		if !strings.HasPrefix(r.URL.Path, "/api/") {
			w.Header().Set("WWW-Authenticate", `Basic realm="RomRunner Server", charset="UTF-8"`)
		}
		jsonError(w, http.StatusUnauthorized, "login required")
		return nil, false
	}
	// Cookie-authenticated changes must come from our own page: browsers
	// won't add a custom header to a cross-site request without CORS.
	if viaCookie && r.Method != http.MethodGet && r.Method != http.MethodHead && r.Header.Get("X-RomRunner") != "1" {
		jsonError(w, http.StatusForbidden, "missing X-RomRunner header")
		return nil, false
	}
	return u, true
}

func (s *Server) user(h userHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if u, ok := s.identify(w, r); ok {
			h(w, r, u)
		}
	}
}

func (s *Server) admin(h userHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		u, ok := s.identify(w, r)
		if !ok {
			return
		}
		if !u.Admin {
			jsonError(w, http.StatusForbidden, "admins only")
			return
		}
		h(w, r, u)
	}
}

func jsonError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	enc.Encode(v)
}

func readJSON(r *http.Request, v any) error {
	return json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(v)
}

// ---- URLs ----

// baseURL: how the client reached us, honouring a reverse proxy's headers.
func baseURL(r *http.Request) string {
	scheme := "http"
	if r.TLS != nil {
		scheme = "https"
	}
	if p := r.Header.Get("X-Forwarded-Proto"); p == "https" || p == "http" {
		scheme = p
	}
	host := r.Host
	if h := r.Header.Get("X-Forwarded-Host"); h != "" {
		host = strings.Split(h, ",")[0]
	}
	return scheme + "://" + strings.TrimSpace(host)
}

func fileURL(rel string) string {
	parts := strings.Split(rel, "/")
	for i, p := range parts {
		parts[i] = url.PathEscape(p)
	}
	return "files/" + strings.Join(parts, "/")
}

func (s *Server) sign(id string) string {
	m := hmac.New(sha256.New, s.secret)
	m.Write([]byte("cover:" + id))
	return hex.EncodeToString(m.Sum(nil))[:24]
}

// coverFile: an image next to the game with the same name, or in a
// "covers"/"boxart" folder beside it.
func (s *Server) coverFile(g Game) string {
	abs, err := s.lib.Abs(g.Path)
	if err != nil {
		return ""
	}
	dir, base := filepath.Dir(abs), strings.TrimSuffix(filepath.Base(abs), filepath.Ext(abs))
	for _, d := range []string{dir, filepath.Join(dir, "covers"), filepath.Join(dir, "boxart"), filepath.Join(dir, ".covers")} {
		for _, ext := range []string{".png", ".jpg", ".jpeg", ".webp"} {
			p := filepath.Join(d, base+ext)
			if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() {
				return p
			}
		}
	}
	return ""
}

// libretroCover guesses the box art on thumbnails.libretro.com from a
// No-Intro style file name, like the app does.
func libretroCover(g Game) string {
	sys := systemByID[g.System]
	if sys == nil || len(sys.Thumbs) == 0 {
		return ""
	}
	folder := sys.Thumbs[0]
	ext := extOf(g.Path)
	for _, t := range sys.Thumbs {
		// gbc/ngc/wsc files prefer the colour system's folder.
		if (ext == "gbc" && strings.Contains(t, "Color")) || (ext == "ngc" && strings.Contains(t, "Color")) || (ext == "wsc" && strings.Contains(t, "Color")) {
			folder = t
		}
	}
	if sys.ID == "genesis" {
		switch ext {
		case "sms":
			folder = "Sega - Master System - Mark III"
		case "gg":
			folder = "Sega - Game Gear"
		}
	}
	name := strings.Map(func(r rune) rune {
		if strings.ContainsRune("&*/:`<>?\\|\"", r) {
			return '_'
		}
		return r
	}, strings.TrimSuffix(path.Base(g.Path), path.Ext(g.Path)))
	return "https://thumbnails.libretro.com/" + url.PathEscape(folder) + "/Named_Boxarts/" + url.PathEscape(name+".png")
}

func (s *Server) coverURL(r *http.Request, g Game) string {
	if s.coverFile(g) != "" {
		return baseURL(r) + "/covers/" + g.ID + "?sig=" + s.sign(g.ID)
	}
	return libretroCover(g)
}

// ---- app endpoints ----

type indexGame struct {
	ID         string `json:"id"`
	Title      string `json:"title"`
	System     string `json:"system"`
	File       string `json:"file"`
	URL        string `json:"url"`
	Size       int64  `json:"size"`
	Screenshot string `json:"screenshot,omitempty"`
	Modified   string `json:"modified"`
}

// handleIndex: the library in the same format as tool/make_index.py, so
// RomRunner's "My servers" reads it directly.
func (s *Server) handleIndex(w http.ResponseWriter, r *http.Request, u *User) {
	games, err := s.lib.Games()
	if err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	out := make([]indexGame, 0, len(games))
	for _, g := range games {
		if g.MultiFile {
			continue // a .cue needs its tracks; the app downloads one file
		}
		out = append(out, indexGame{
			ID: g.ID, Title: g.Title, System: g.System, File: path.Base(g.Path), URL: fileURL(g.Path),
			Size: g.Size, Screenshot: s.coverURL(r, g), Modified: g.Modified.Format(time.RFC3339),
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"name": s.name, "server": "RomRunner Server " + Version,
		"generated": time.Now().UTC().Format(time.RFC3339), "games": out,
	})
}

// handleFile serves a game with Range support, so downloads resume.
func (s *Server) handleFile(w http.ResponseWriter, r *http.Request, u *User) {
	rel := strings.TrimPrefix(r.URL.Path, "/files/")
	abs, err := s.lib.Abs(rel)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	f, err := os.Open(abs)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || !st.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename*=UTF-8''%s", url.PathEscape(filepath.Base(abs))))
	w.Header().Set("Cache-Control", "private, max-age=0")
	http.ServeContent(w, r, "", st.ModTime(), f)
}

func (s *Server) handleCover(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !hmac.Equal([]byte(r.URL.Query().Get("sig")), []byte(s.sign(id))) {
		http.NotFound(w, r)
		return
	}
	g, ok := s.lib.Find(id)
	if !ok {
		http.NotFound(w, r)
		return
	}
	p := s.coverFile(g)
	if p == "" {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Cache-Control", "private, max-age=86400")
	http.ServeFile(w, r, p)
}

// ---- web page endpoints ----

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var req struct{ User, Password string }
	if readJSON(r, &req) != nil {
		jsonError(w, http.StatusBadRequest, "bad request")
		return
	}
	if r.Header.Get("X-RomRunner") != "1" {
		jsonError(w, http.StatusForbidden, "missing X-RomRunner header")
		return
	}
	u, err := s.auth.Check(req.User, req.Password, clientIP(r))
	if err != nil {
		code := http.StatusUnauthorized
		if errors.Is(err, errTooMany) {
			code = http.StatusTooManyRequests
		}
		jsonError(w, code, err.Error())
		return
	}
	http.SetCookie(w, &http.Cookie{
		Name: sessionName, Value: s.auth.NewSession(u), Path: "/", HttpOnly: true,
		SameSite: http.SameSiteLaxMode, Secure: strings.HasPrefix(baseURL(r), "https:"),
		MaxAge: int(sessionTTL.Seconds()),
	})
	writeJSON(w, http.StatusOK, map[string]any{"name": u.Name, "admin": u.Admin})
}

func (s *Server) handleLogout(w http.ResponseWriter, r *http.Request) {
	if c, err := r.Cookie(sessionName); err == nil {
		s.auth.EndSession(c.Value)
	}
	http.SetCookie(w, &http.Cookie{Name: sessionName, Value: "", Path: "/", MaxAge: -1, HttpOnly: true})
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleMe(w http.ResponseWriter, r *http.Request, u *User) {
	writeJSON(w, http.StatusOK, map[string]any{
		"name": u.Name, "admin": u.Admin, "server": s.name, "version": Version, "address": baseURL(r) + "/",
	})
}

type libGame struct {
	Game
	Cover string `json:"cover,omitempty"`
}

func (s *Server) handleLibrary(w http.ResponseWriter, r *http.Request, u *User) {
	games, err := s.lib.Games()
	if err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	out := make([]libGame, len(games))
	var total int64
	for i, g := range games {
		out[i] = libGame{g, s.coverURL(r, g)}
		total += g.Size
	}
	free, size := diskSpace(s.lib.Root)
	writeJSON(w, http.StatusOK, map[string]any{
		"games": out, "bytes": total, "diskFree": free, "diskTotal": size,
	})
}

func (s *Server) handleSystems(w http.ResponseWriter, r *http.Request, u *User) {
	writeJSON(w, http.StatusOK, systems)
}

// handleUpload streams the request body to <system folder>/<name>. The
// body is the raw file (no multipart), so any size works with constant
// memory; it lands in a hidden temp file and is renamed when complete.
func (s *Server) handleUpload(w http.ResponseWriter, r *http.Request, u *User) {
	q := r.URL.Query()
	name := safeName(q.Get("name"))
	if name == "" || extOf(name) == "" {
		jsonError(w, http.StatusBadRequest, "the file needs a name with an extension")
		return
	}
	var folder string
	if id := q.Get("system"); id != "" {
		sys := systemByID[id]
		if sys == nil {
			jsonError(w, http.StatusBadRequest, "unknown system "+id)
			return
		}
		folder = s.lib.FolderFor(sys)
	} else if sys := classify(name); sys != nil {
		folder = s.lib.FolderFor(sys)
	} else {
		jsonError(w, http.StatusBadRequest, "pick a system for "+name+": its extension is used by several")
		return
	}
	rel := folder + "/" + name
	dest, err := s.lib.Abs(rel)
	if err != nil {
		jsonError(w, http.StatusBadRequest, err.Error())
		return
	}
	if _, err := os.Stat(dest); err == nil && q.Get("replace") != "1" {
		jsonError(w, http.StatusConflict, name+" is already in "+folder)
		return
	}
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	tmp, err := os.CreateTemp(filepath.Dir(dest), ".upload-*")
	if err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	defer os.Remove(tmp.Name())
	body := http.MaxBytesReader(w, r.Body, s.maxUpload)
	n, err := io.Copy(tmp, body)
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			jsonError(w, http.StatusRequestEntityTooLarge, "file is larger than the upload limit")
			return
		}
		jsonError(w, http.StatusBadRequest, "upload interrupted: "+err.Error())
		return
	}
	if r.ContentLength > 0 && n != r.ContentLength {
		jsonError(w, http.StatusBadRequest, "upload incomplete")
		return
	}
	if err := os.Rename(tmp.Name(), dest); err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	os.Chmod(dest, 0o644)
	s.lib.Invalidate()
	log.Printf("upload: %s added %s (%d bytes)", u.Name, rel, n)
	writeJSON(w, http.StatusCreated, map[string]any{"path": rel, "size": n, "id": gameID(rel)})
}

// handleMove renames a game and/or moves it to another system's folder.
func (s *Server) handleMove(w http.ResponseWriter, r *http.Request, u *User) {
	var req struct{ ID, Name, System string }
	if readJSON(r, &req) != nil {
		jsonError(w, http.StatusBadRequest, "bad request")
		return
	}
	g, ok := s.lib.Find(req.ID)
	if !ok {
		jsonError(w, http.StatusNotFound, "no such game")
		return
	}
	name := path.Base(g.Path)
	if req.Name != "" {
		name = safeName(req.Name)
		if extOf(name) == "" {
			name += path.Ext(g.Path)
		}
	}
	folder := path.Dir(g.Path)
	if req.System != "" && req.System != g.System {
		sys := systemByID[req.System]
		if sys == nil {
			jsonError(w, http.StatusBadRequest, "unknown system")
			return
		}
		folder = s.lib.FolderFor(sys)
	}
	rel := path.Join(folder, name)
	if rel == g.Path {
		writeJSON(w, http.StatusOK, map[string]any{"path": rel, "id": g.ID})
		return
	}
	from, err1 := s.lib.Abs(g.Path)
	to, err2 := s.lib.Abs(rel)
	if err1 != nil || err2 != nil || name == "" {
		jsonError(w, http.StatusBadRequest, "bad name")
		return
	}
	if _, err := os.Stat(to); err == nil {
		jsonError(w, http.StatusConflict, rel+" already exists")
		return
	}
	os.MkdirAll(filepath.Dir(to), 0o755)
	if err := os.Rename(from, to); err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	// Bring a same-named cover along.
	if c := s.coverFile(g); c != "" && filepath.Dir(c) == filepath.Dir(from) {
		os.Rename(c, filepath.Join(filepath.Dir(to), strings.TrimSuffix(name, path.Ext(name))+filepath.Ext(c)))
	}
	s.lib.Invalidate()
	log.Printf("move: %s moved %s to %s", u.Name, g.Path, rel)
	writeJSON(w, http.StatusOK, map[string]any{"path": rel, "id": gameID(rel)})
}

// handleDelete moves a game to <library>/.trash rather than erasing it.
func (s *Server) handleDelete(w http.ResponseWriter, r *http.Request, u *User) {
	var req struct{ ID string }
	if readJSON(r, &req) != nil {
		jsonError(w, http.StatusBadRequest, "bad request")
		return
	}
	g, ok := s.lib.Find(req.ID)
	if !ok {
		jsonError(w, http.StatusNotFound, "no such game")
		return
	}
	from, err := s.lib.Abs(g.Path)
	if err != nil {
		jsonError(w, http.StatusBadRequest, err.Error())
		return
	}
	trash := filepath.Join(s.lib.Root, ".trash", time.Now().Format("2006-01-02"), filepath.FromSlash(path.Dir(g.Path)))
	if err := os.MkdirAll(trash, 0o755); err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if err := os.Rename(from, filepath.Join(trash, filepath.Base(from))); err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.lib.Invalidate()
	log.Printf("delete: %s moved %s to .trash", u.Name, g.Path)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleRescan(w http.ResponseWriter, r *http.Request, u *User) {
	s.lib.Invalidate()
	games, err := s.lib.Games()
	if err != nil {
		jsonError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]int{"games": len(games)})
}

func (s *Server) handleUsers(w http.ResponseWriter, r *http.Request, u *User) {
	writeJSON(w, http.StatusOK, s.auth.Users())
}

func (s *Server) handleSetUser(w http.ResponseWriter, r *http.Request, u *User) {
	var req struct {
		Name, Password string
		Admin          bool
	}
	if readJSON(r, &req) != nil {
		jsonError(w, http.StatusBadRequest, "bad request")
		return
	}
	if strings.EqualFold(req.Name, u.Name) && !req.Admin {
		jsonError(w, http.StatusBadRequest, "you can't remove your own admin role")
		return
	}
	if err := s.auth.SetUser(req.Name, req.Password, req.Admin); err != nil {
		jsonError(w, http.StatusBadRequest, err.Error())
		return
	}
	log.Printf("users: %s saved user %s (admin=%v)", u.Name, req.Name, req.Admin)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleDeleteUser(w http.ResponseWriter, r *http.Request, u *User) {
	var req struct{ Name string }
	if readJSON(r, &req) != nil {
		jsonError(w, http.StatusBadRequest, "bad request")
		return
	}
	if strings.EqualFold(req.Name, u.Name) {
		jsonError(w, http.StatusBadRequest, "you can't remove yourself")
		return
	}
	if err := s.auth.DeleteUser(req.Name); err != nil {
		jsonError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handlePassword(w http.ResponseWriter, r *http.Request, u *User) {
	var req struct{ Current, New string }
	if readJSON(r, &req) != nil {
		jsonError(w, http.StatusBadRequest, "bad request")
		return
	}
	if _, err := s.auth.Check(u.Name, req.Current, clientIP(r)); err != nil {
		jsonError(w, http.StatusForbidden, "current password is wrong")
		return
	}
	if err := s.auth.SetUser(u.Name, req.New, u.Admin); err != nil {
		jsonError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}
