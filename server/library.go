package main

import (
	"crypto/sha1"
	"encoding/hex"
	"errors"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

// Game is one file in the library.
type Game struct {
	ID        string    `json:"id"`
	Title     string    `json:"title"`
	System    string    `json:"system"`
	Path      string    `json:"path"` // relative to the library root, "/" separated
	Size      int64     `json:"size"`
	Modified  time.Time `json:"modified"`
	MultiFile bool      `json:"multiFile,omitempty"` // a .cue/.gdi/.m3u that needs its track files
}

// Library scans a folder of games, organised (ideally) in system folders.
type Library struct {
	Root string

	mu      sync.Mutex
	games   []Game
	scanned time.Time
}

var errOutside = errors.New("path outside the library")

func gameID(rel string) string {
	h := sha1.Sum([]byte(rel))
	return hex.EncodeToString(h[:6])
}

func titleOf(name string) string {
	base := path.Base(name)
	if e := path.Ext(base); len(e) > 0 && len(e) <= 6 {
		base = strings.TrimSuffix(base, e)
	}
	return strings.TrimSpace(strings.ReplaceAll(base, "_", " "))
}

// Games returns the library, rescanning if the last scan is older than a
// minute or Invalidate was called.
func (l *Library) Games() ([]Game, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.games != nil && time.Since(l.scanned) < time.Minute {
		return l.games, nil
	}
	games, err := l.scan()
	if err != nil {
		return nil, err
	}
	l.games, l.scanned = games, time.Now()
	return games, nil
}

func (l *Library) Invalidate() {
	l.mu.Lock()
	l.games = nil
	l.mu.Unlock()
}

func (l *Library) scan() ([]Game, error) {
	games := []Game{}
	err := filepath.WalkDir(l.Root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil // unreadable entry: skip it
		}
		name := d.Name()
		if strings.HasPrefix(name, ".") && p != l.Root {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if d.IsDir() || !d.Type().IsRegular() {
			return nil
		}
		rel, err := filepath.Rel(l.Root, p)
		if err != nil {
			return nil
		}
		rel = filepath.ToSlash(rel)
		ext := extOf(name)
		sys := classify(rel)
		if sys == nil {
			return nil
		}
		// .bin/.img are games for cartridge systems, tracks for disc ones.
		if companions[ext] && !((ext == "bin" || ext == "img") && (sys.ID == "genesis" || sys.ID == "a2600")) {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		games = append(games, Game{
			ID:        gameID(rel),
			Title:     titleOf(name),
			System:    sys.ID,
			Path:      rel,
			Size:      info.Size(),
			Modified:  info.ModTime().UTC(),
			MultiFile: ext == "cue" || ext == "gdi" || ext == "m3u" || ext == "ccd",
		})
		return nil
	})
	order := map[string]int{}
	for i, s := range systems {
		order[s.ID] = i
	}
	sort.Slice(games, func(i, j int) bool {
		if games[i].System != games[j].System {
			return order[games[i].System] < order[games[j].System]
		}
		return strings.ToLower(games[i].Title) < strings.ToLower(games[j].Title)
	})
	return games, err
}

// Abs turns a library-relative path into an absolute one inside the root,
// refusing anything that would leave it (.., absolute paths, symlinks out).
func (l *Library) Abs(rel string) (string, error) {
	rel = strings.TrimPrefix(path.Clean("/"+strings.ReplaceAll(rel, "\\", "/")), "/")
	if rel == "" || rel == "." {
		return "", errOutside
	}
	for _, part := range strings.Split(rel, "/") {
		if part == ".." || strings.HasPrefix(part, ".") {
			return "", errOutside
		}
	}
	abs := filepath.Join(l.Root, filepath.FromSlash(rel))
	root, err := filepath.EvalSymlinks(l.Root)
	if err != nil {
		return "", err
	}
	// The deepest existing parent must still resolve inside the root.
	check := abs
	for {
		real, err := filepath.EvalSymlinks(check)
		if err == nil {
			if real != root && !strings.HasPrefix(real, root+string(filepath.Separator)) {
				return "", errOutside
			}
			break
		}
		parent := filepath.Dir(check)
		if parent == check {
			return "", errOutside
		}
		check = parent
	}
	return abs, nil
}

// Find returns the game with id.
func (l *Library) Find(id string) (Game, bool) {
	games, _ := l.Games()
	for _, g := range games {
		if g.ID == id {
			return g, true
		}
	}
	return Game{}, false
}

// FolderFor: where new games for a system go, "<root>/<System name>". An
// existing folder that already means that system is reused.
func (l *Library) FolderFor(sys *System) string {
	entries, _ := os.ReadDir(l.Root)
	for _, e := range entries {
		if e.IsDir() && !strings.HasPrefix(e.Name(), ".") {
			if s := systemForFolder(e.Name()); s != nil && s.ID == sys.ID {
				return e.Name()
			}
		}
	}
	return safeName(sys.Name)
}

// safeName strips characters that are trouble in file names on any OS.
func safeName(s string) string {
	s = strings.Map(func(r rune) rune {
		if strings.ContainsRune(`/\:*?"<>|`, r) || r < 32 {
			return -1
		}
		return r
	}, s)
	s = strings.TrimSpace(strings.Trim(s, "."))
	if len(s) > 200 {
		s = s[:200]
	}
	return s
}
