package main

import (
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	pbkdfRounds  = 210_000
	sessionTTL   = 30 * 24 * time.Hour
	sessionName  = "rr_session"
	minPassword  = 8
	loginWindow  = 15 * time.Minute
	loginAllowed = 10 // failed logins per IP per window
)

// User is an account. Admins can upload, move, delete and manage users;
// everyone else can browse and download.
type User struct {
	Name    string    `json:"name"`
	Admin   bool      `json:"admin"`
	Salt    string    `json:"salt"`
	Hash    string    `json:"hash"`
	Created time.Time `json:"created"`
}

type session struct {
	user    string
	expires time.Time
}

// Auth keeps users in <data>/users.json and sessions in memory (a restart
// signs the web page out; the app uses Basic auth and doesn't notice).
type Auth struct {
	file string

	mu       sync.Mutex
	users    map[string]*User
	sessions map[string]session
	failures map[string][]time.Time
}

var (
	errBadLogin  = errors.New("wrong user name or password")
	errTooMany   = errors.New("too many failed sign-ins; wait a few minutes")
	errUserName  = errors.New("user names are 1-32 letters, digits, '.', '-' or '_'")
	errShortPass = errors.New("passwords need at least 8 characters")
)

func newAuth(dataDir string) (*Auth, error) {
	a := &Auth{
		file:     filepath.Join(dataDir, "users.json"),
		users:    map[string]*User{},
		sessions: map[string]session{},
		failures: map[string][]time.Time{},
	}
	b, err := os.ReadFile(a.file)
	if err == nil {
		var list []*User
		if err := json.Unmarshal(b, &list); err != nil {
			return nil, err
		}
		for _, u := range list {
			a.users[strings.ToLower(u.Name)] = u
		}
	} else if !os.IsNotExist(err) {
		return nil, err
	}
	return a, nil
}

func (a *Auth) HasUsers() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return len(a.users) > 0
}

func hashPassword(password string, salt []byte) string {
	k, _ := pbkdf2.Key(sha256.New, password, salt, pbkdfRounds, 32)
	return base64.RawStdEncoding.EncodeToString(k)
}

func validName(n string) bool {
	if n == "" || len(n) > 32 {
		return false
	}
	for _, r := range n {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '.' || r == '-' || r == '_') {
			return false
		}
	}
	return true
}

// SetUser creates a user or changes one's password/role.
func (a *Auth) SetUser(name, password string, admin bool) error {
	if !validName(name) {
		return errUserName
	}
	if len(password) < minPassword {
		return errShortPass
	}
	salt := make([]byte, 16)
	rand.Read(salt)
	a.mu.Lock()
	defer a.mu.Unlock()
	key := strings.ToLower(name)
	u := a.users[key]
	if u == nil {
		u = &User{Name: name, Created: time.Now().UTC()}
		a.users[key] = u
	}
	u.Admin = admin
	u.Salt = base64.RawStdEncoding.EncodeToString(salt)
	u.Hash = hashPassword(password, salt)
	// A new password signs out the user's web sessions.
	for t, s := range a.sessions {
		if s.user == key {
			delete(a.sessions, t)
		}
	}
	return a.saveLocked()
}

func (a *Auth) DeleteUser(name string) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	key := strings.ToLower(name)
	u := a.users[key]
	if u == nil {
		return errors.New("no such user")
	}
	if u.Admin {
		admins := 0
		for _, x := range a.users {
			if x.Admin {
				admins++
			}
		}
		if admins == 1 {
			return errors.New("can't remove the last admin")
		}
	}
	delete(a.users, key)
	for t, s := range a.sessions {
		if s.user == key {
			delete(a.sessions, t)
		}
	}
	return a.saveLocked()
}

func (a *Auth) Users() []User {
	a.mu.Lock()
	defer a.mu.Unlock()
	list := make([]User, 0, len(a.users))
	for _, u := range a.users {
		list = append(list, User{Name: u.Name, Admin: u.Admin, Created: u.Created})
	}
	sort.Slice(list, func(i, j int) bool { return strings.ToLower(list[i].Name) < strings.ToLower(list[j].Name) })
	return list
}

func (a *Auth) saveLocked() error {
	list := make([]*User, 0, len(a.users))
	for _, u := range a.users {
		list = append(list, u)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Name < list[j].Name })
	b, _ := json.MarshalIndent(list, "", "  ")
	tmp := a.file + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, a.file)
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

// Check verifies a password, rate-limiting failures per client IP.
func (a *Auth) Check(name, password, ip string) (*User, error) {
	a.mu.Lock()
	now := time.Now()
	recent := a.failures[ip][:0]
	for _, t := range a.failures[ip] {
		if now.Sub(t) < loginWindow {
			recent = append(recent, t)
		}
	}
	a.failures[ip] = recent
	if len(recent) >= loginAllowed {
		a.mu.Unlock()
		return nil, errTooMany
	}
	u := a.users[strings.ToLower(name)]
	a.mu.Unlock()

	// Hash even for unknown users, so timing doesn't reveal which exist.
	salt := []byte("romrunner-no-such-user")
	want := "x"
	if u != nil {
		salt, _ = base64.RawStdEncoding.DecodeString(u.Salt)
		want = u.Hash
	}
	got := hashPassword(password, salt)
	if u == nil || subtle.ConstantTimeCompare([]byte(got), []byte(want)) != 1 {
		a.mu.Lock()
		a.failures[ip] = append(a.failures[ip], now)
		a.mu.Unlock()
		return nil, errBadLogin
	}
	a.mu.Lock()
	delete(a.failures, ip)
	a.mu.Unlock()
	return u, nil
}

func (a *Auth) NewSession(u *User) string {
	b := make([]byte, 32)
	rand.Read(b)
	token := base64.RawURLEncoding.EncodeToString(b)
	a.mu.Lock()
	a.sessions[token] = session{user: strings.ToLower(u.Name), expires: time.Now().Add(sessionTTL)}
	a.mu.Unlock()
	return token
}

func (a *Auth) EndSession(token string) {
	a.mu.Lock()
	delete(a.sessions, token)
	a.mu.Unlock()
}

// sessionUser resolves a session cookie.
func (a *Auth) sessionUser(token string) *User {
	a.mu.Lock()
	defer a.mu.Unlock()
	s, ok := a.sessions[token]
	if !ok {
		return nil
	}
	if time.Now().After(s.expires) {
		delete(a.sessions, token)
		return nil
	}
	return a.users[s.user]
}

// Identify returns the signed-in user: a session cookie (the web page) or
// HTTP Basic auth (the app, curl). viaCookie says which.
func (a *Auth) Identify(r *http.Request) (u *User, viaCookie bool, err error) {
	if c, e := r.Cookie(sessionName); e == nil {
		if u := a.sessionUser(c.Value); u != nil {
			return u, true, nil
		}
	}
	if name, pass, ok := r.BasicAuth(); ok {
		u, err := a.Check(name, pass, clientIP(r))
		return u, false, err
	}
	return nil, false, nil
}

func randomPassword() string {
	b := make([]byte, 12)
	rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}
