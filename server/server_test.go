package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type fixture struct {
	t    *testing.T
	root string
	srv  *Server
	ts   *httptest.Server
}

func newFixture(t *testing.T) *fixture {
	t.Helper()
	root, data := t.TempDir(), t.TempDir()
	write := func(rel, body string) {
		p := filepath.Join(root, rel)
		os.MkdirAll(filepath.Dir(p), 0o755)
		os.WriteFile(p, []byte(body), 0o644)
	}
	write("GBA/Adventure (World).gba", "gba-rom")
	write("GBA/Adventure (World).png", "png")
	write("NES/Quest.nes", "nes-rom-0123456789")
	write("PS1/Disc Game.cue", "FILE x.bin")
	write("PS1/Disc Game.bin", "bin")
	write("PS1/Single.chd", "chd")
	write("loose/thing.zip", "zip")       // ambiguous, no system folder: skipped
	write("Genesis/Sonic-like.bin", "md") // a .bin is a cartridge on Genesis
	write("random/notes.txt", "text")
	write(".trash/old.gba", "x")
	auth, err := newAuth(data)
	if err != nil {
		t.Fatal(err)
	}
	if err := auth.SetUser("admin", "correct horse", true); err != nil {
		t.Fatal(err)
	}
	auth.SetUser("kid", "player-two", false)
	srv, err := NewServer(&Library{Root: root}, auth, data, "Test", 1<<20)
	if err != nil {
		t.Fatal(err)
	}
	ts := httptest.NewServer(srv)
	t.Cleanup(ts.Close)
	return &fixture{t, root, srv, ts}
}

func (f *fixture) do(method, path, user, pass string, body io.Reader, hdr map[string]string) (*http.Response, []byte) {
	f.t.Helper()
	req, _ := http.NewRequest(method, f.ts.URL+path, body)
	if user != "" {
		req.SetBasicAuth(user, pass)
	}
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		f.t.Fatal(err)
	}
	defer res.Body.Close()
	b, _ := io.ReadAll(res.Body)
	return res, b
}

func TestClassify(t *testing.T) {
	cases := map[string]string{
		"GBA/a.gba": "gba", "gba.gba": "gba", "Game Boy/x.gbc": "gb", "Mega Drive/x.md": "genesis",
		"PSX/x.chd": "ps1", "Nintendo 64/x.z64": "n64", "x.sfc": "snes", "loose.zip": "", "x.iso": "",
		"PS2/x.iso": "ps2", "Arcade/pacthing.zip": "arcade",
	}
	for in, want := range cases {
		got := ""
		if s := classify(in); s != nil {
			got = s.ID
		}
		if got != want {
			t.Errorf("classify(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestIndex(t *testing.T) {
	f := newFixture(t)
	res, _ := f.do("GET", "/index.json", "", "", nil, nil)
	if res.StatusCode != 401 || res.Header.Get("WWW-Authenticate") == "" {
		t.Fatalf("no login: got %d", res.StatusCode)
	}
	res, body := f.do("GET", "/index.json", "kid", "player-two", nil, nil)
	if res.StatusCode != 200 {
		t.Fatalf("index: %d %s", res.StatusCode, body)
	}
	var idx struct {
		Name  string
		Games []indexGame
	}
	json.Unmarshal(body, &idx)
	got := map[string]indexGame{}
	for _, g := range idx.Games {
		got[g.File] = g
	}
	for _, want := range []string{"Adventure (World).gba", "Quest.nes", "Single.chd", "Sonic-like.bin"} {
		if _, ok := got[want]; !ok {
			t.Errorf("index is missing %s: %s", want, body)
		}
	}
	for _, not := range []string{"Disc Game.cue", "Disc Game.bin", "thing.zip", "notes.txt", "old.gba", "Adventure (World).png"} {
		if _, ok := got[not]; ok {
			t.Errorf("index should not list %s", not)
		}
	}
	a := got["Adventure (World).gba"]
	if a.System != "gba" || a.URL != "files/GBA/Adventure%20%28World%29.gba" || a.Size != 7 {
		t.Errorf("entry: %+v", a)
	}
	if !strings.Contains(a.Screenshot, "/covers/"+a.ID+"?sig=") {
		t.Errorf("local cover not used: %s", a.Screenshot)
	}
	if q := got["Quest.nes"].Screenshot; q != "https://thumbnails.libretro.com/Nintendo%20-%20Nintendo%20Entertainment%20System/Named_Boxarts/Quest.png" {
		t.Errorf("libretro cover: %s", q)
	}
	// Cover: signed URL works without login, a wrong signature doesn't.
	path := a.Screenshot[strings.Index(a.Screenshot, "/covers/"):]
	if res, b := f.do("GET", path, "", "", nil, nil); res.StatusCode != 200 || string(b) != "png" {
		t.Errorf("cover: %d", res.StatusCode)
	}
	if res, _ := f.do("GET", "/covers/"+a.ID+"?sig=00", "", "", nil, nil); res.StatusCode != 404 {
		t.Errorf("forged cover sig: %d", res.StatusCode)
	}
}

func TestDownloadResume(t *testing.T) {
	f := newFixture(t)
	res, b := f.do("GET", "/files/NES/Quest.nes", "kid", "player-two", nil, map[string]string{"Range": "bytes=4-"})
	if res.StatusCode != 206 || string(b) != "rom-0123456789" {
		t.Fatalf("range: %d %q", res.StatusCode, b)
	}
	if res.Header.Get("Access-Control-Allow-Origin") != "*" {
		t.Error("files need CORS for the web app")
	}
	for _, bad := range []string{"/files/../../etc/passwd", "/files/%2e%2e/%2e%2e/etc/passwd", "/files/.trash/old.gba", "/files/GBA/nope.gba"} {
		if res, _ := f.do("GET", bad, "kid", "player-two", nil, nil); res.StatusCode != 404 {
			t.Errorf("%s: %d", bad, res.StatusCode)
		}
	}
}

func TestSymlinkEscape(t *testing.T) {
	f := newFixture(t)
	outside := t.TempDir()
	os.WriteFile(filepath.Join(outside, "secret.gba"), []byte("secret"), 0o644)
	if err := os.Symlink(outside, filepath.Join(f.root, "GBA", "link")); err != nil {
		t.Skip("no symlinks")
	}
	if res, _ := f.do("GET", "/files/GBA/link/secret.gba", "kid", "player-two", nil, nil); res.StatusCode != 404 {
		t.Errorf("symlink out of the library: %d", res.StatusCode)
	}
}

func TestUploadMoveDelete(t *testing.T) {
	f := newFixture(t)
	up := func(user, pass, q, body string) (*http.Response, []byte) {
		return f.do("POST", "/api/upload?"+q, user, pass, strings.NewReader(body), nil)
	}
	if res, _ := up("kid", "player-two", "name=x.gba", "x"); res.StatusCode != 403 {
		t.Errorf("non-admin upload: %d", res.StatusCode)
	}
	if res, b := up("admin", "correct horse", "name=New%20Game.sfc", "snes"); res.StatusCode != 201 {
		t.Fatalf("upload: %d %s", res.StatusCode, b)
	}
	if b, _ := os.ReadFile(filepath.Join(f.root, "SNES", "New Game.sfc")); string(b) != "snes" {
		t.Errorf("upload landed wrong: %q", b)
	}
	if res, _ := up("admin", "correct horse", "name=New%20Game.sfc", "again"); res.StatusCode != 409 {
		t.Errorf("duplicate upload: %d", res.StatusCode)
	}
	if res, _ := up("admin", "correct horse", "name=disc.iso", "iso"); res.StatusCode != 400 {
		t.Errorf("ambiguous upload without system: %d", res.StatusCode)
	}
	if res, b := up("admin", "correct horse", "name=disc.chd&system=ps1", "chd"); res.StatusCode != 201 || !strings.Contains(string(b), `"PS1/disc.chd"`) {
		t.Errorf("upload into existing PS1 folder: %d %s", res.StatusCode, b)
	}
	if res, _ := up("admin", "correct horse", "name=..%2F..%2Fevil.gba", "x"); res.StatusCode != 201 {
		t.Errorf("slashes are stripped from names: %d", res.StatusCode)
	}
	if _, err := os.Stat(filepath.Join(f.root, "GBA", "....evil.gba")); err != nil {
		if _, err2 := os.Stat(filepath.Join(f.root, "GBA", "evil.gba")); err2 != nil {
			entries, _ := os.ReadDir(filepath.Join(f.root, "GBA"))
			t.Errorf("sanitised upload missing, GBA has %v", entries)
		}
	}
	big := strings.Repeat("x", 2<<20)
	if res, _ := up("admin", "correct horse", "name=big.gba", big); res.StatusCode != 413 {
		t.Errorf("over the limit: %d", res.StatusCode)
	}
	if _, err := os.Stat(filepath.Join(f.root, "GBA", "big.gba")); err == nil {
		t.Error("partial upload left behind")
	}

	id := gameID("SNES/New Game.sfc")
	body, _ := json.Marshal(map[string]string{"id": id, "name": "Renamed", "system": "gba"})
	res, b := f.do("POST", "/api/move", "admin", "correct horse", bytes.NewReader(body), nil)
	if res.StatusCode != 200 || !strings.Contains(string(b), `"GBA/Renamed.sfc"`) {
		t.Fatalf("move: %d %s", res.StatusCode, b)
	}
	body, _ = json.Marshal(map[string]string{"id": gameID("GBA/Renamed.sfc")})
	if res, b := f.do("POST", "/api/delete", "admin", "correct horse", bytes.NewReader(body), nil); res.StatusCode != 200 {
		t.Fatalf("delete: %d %s", res.StatusCode, b)
	}
	matches, _ := filepath.Glob(filepath.Join(f.root, ".trash", "*", "GBA", "Renamed.sfc"))
	if len(matches) != 1 {
		t.Error("deleted game should be in .trash")
	}
}

func TestWebSession(t *testing.T) {
	f := newFixture(t)
	login := func(pass string, hdr map[string]string) (*http.Response, []byte) {
		b, _ := json.Marshal(map[string]string{"user": "admin", "password": pass})
		return f.do("POST", "/api/login", "", "", bytes.NewReader(b), hdr)
	}
	csrf := map[string]string{"X-RomRunner": "1", "Content-Type": "application/json"}
	if res, _ := login("correct horse", nil); res.StatusCode != 403 {
		t.Errorf("login without header: %d", res.StatusCode)
	}
	res, _ := login("correct horse", csrf)
	if res.StatusCode != 200 {
		t.Fatalf("login: %d", res.StatusCode)
	}
	var cookie *http.Cookie
	for _, c := range res.Cookies() {
		if c.Name == sessionName {
			cookie = c
		}
	}
	if cookie == nil || !cookie.HttpOnly {
		t.Fatal("no HttpOnly session cookie")
	}
	withCookie := func(method, path string, hdr map[string]string) int {
		req, _ := http.NewRequest(method, f.ts.URL+path, strings.NewReader("{}"))
		req.AddCookie(cookie)
		for k, v := range hdr {
			req.Header.Set(k, v)
		}
		res, _ := http.DefaultClient.Do(req)
		res.Body.Close()
		return res.StatusCode
	}
	if c := withCookie("GET", "/api/library", nil); c != 200 {
		t.Errorf("library with cookie: %d", c)
	}
	if c := withCookie("POST", "/api/rescan", nil); c != 403 {
		t.Errorf("cookie POST without header must be refused (CSRF): %d", c)
	}
	if c := withCookie("POST", "/api/rescan", csrf); c != 200 {
		t.Errorf("cookie POST with header: %d", c)
	}
	withCookie("POST", "/api/logout", csrf)
	if c := withCookie("GET", "/api/library", nil); c != 401 {
		t.Errorf("after logout: %d", c)
	}
}

func TestLoginRateLimit(t *testing.T) {
	f := newFixture(t)
	for i := 0; i < loginAllowed; i++ {
		f.do("GET", "/index.json", "admin", "wrong", nil, nil)
	}
	if res, _ := f.do("GET", "/index.json", "admin", "correct horse", nil, nil); res.StatusCode != 429 {
		t.Errorf("after %d failures: %d", loginAllowed, res.StatusCode)
	}
}

func TestUsers(t *testing.T) {
	f := newFixture(t)
	post := func(path string, v any) int {
		b, _ := json.Marshal(v)
		res, _ := f.do("POST", path, "admin", "correct horse", bytes.NewReader(b), nil)
		return res.StatusCode
	}
	if c := post("/api/users", map[string]any{"name": "guest", "password": "short"}); c != 400 {
		t.Errorf("short password: %d", c)
	}
	if c := post("/api/users", map[string]any{"name": "bad name!", "password": "longenough"}); c != 400 {
		t.Errorf("bad name: %d", c)
	}
	if c := post("/api/users", map[string]any{"name": "guest", "password": "longenough"}); c != 200 {
		t.Errorf("add user: %d", c)
	}
	if c := post("/api/users/delete", map[string]any{"name": "admin"}); c != 400 {
		t.Errorf("deleting yourself: %d", c)
	}
	if c := post("/api/users/delete", map[string]any{"name": "guest"}); c != 200 {
		t.Errorf("delete user: %d", c)
	}
	// users.json never holds a plain password.
	b, _ := os.ReadFile(f.srv.auth.file)
	if strings.Contains(string(b), "correct horse") || !strings.Contains(string(b), `"hash"`) {
		t.Error("users.json should hold hashes only")
	}
}
