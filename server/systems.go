package main

import (
	_ "embed"
	"encoding/json"
	"path"
	"regexp"
	"strings"
)

// System is one console, as the app defines it (systems.json is generated
// from app/lib/models/console.dart by tool/gen_server_systems.py).
type System struct {
	ID       string   `json:"id"`
	Name     string   `json:"name"`
	FullName string   `json:"fullName"`
	Color    string   `json:"color"`
	Ext      []string `json:"ext"`
	Also     []string `json:"also"`
	Hints    []string `json:"hints"`
	BuiltIn  bool     `json:"builtIn"`
	Thumbs   []string `json:"thumbs"`
}

//go:embed systems.json
var systemsJSON []byte

var (
	systems    []System
	systemByID = map[string]*System{}
	nonAlnum   = regexp.MustCompile(`[^a-z0-9]`)
)

// Extensions several systems use; a file with one needs its folder to say
// which system it is.
var ambiguous = map[string]bool{"bin": true, "zip": true, "7z": true, "img": true, "iso": true, "ciso": true}

// Files that belong to a game but aren't the game (cue sheet tracks, saves,
// art). Never listed on their own.
var companions = map[string]bool{
	"bin": true, "img": true, "sub": true, "sbi": true, "sav": true, "srm": true, "state": true,
	"txt": true, "nfo": true, "jpg": true, "jpeg": true, "png": true, "json": true, "part": true,
}

func init() {
	if err := json.Unmarshal(systemsJSON, &systems); err != nil {
		panic(err)
	}
	for i := range systems {
		systemByID[systems[i].ID] = &systems[i]
	}
}

func (s *System) accepts(ext string) bool {
	for _, e := range s.Ext {
		if e == ext {
			return true
		}
	}
	for _, e := range s.Also {
		if e == ext {
			return true
		}
	}
	return false
}

func extOf(name string) string {
	return strings.TrimPrefix(strings.ToLower(path.Ext(name)), ".")
}

// systemForFolder: the system a folder name means ("GBA", "Mega Drive", "PSX").
func systemForFolder(folder string) *System {
	n := nonAlnum.ReplaceAllString(strings.ToLower(folder), "")
	if n == "" {
		return nil
	}
	for i := range systems {
		for _, h := range systems[i].Hints {
			if h == n {
				return &systems[i]
			}
		}
	}
	return nil
}

// classify decides a file's system from its folders (innermost first) and
// its extension, like the app's library. Nil if it isn't clear.
func classify(rel string) *System {
	ext := extOf(rel)
	dirs := strings.Split(path.Dir(rel), "/")
	for i := len(dirs) - 1; i >= 0; i-- {
		if s := systemForFolder(dirs[i]); s != nil {
			if s.accepts(ext) || ambiguous[ext] || ext == "cue" || ext == "chd" || ext == "m3u" {
				return s
			}
		}
	}
	if ambiguous[ext] {
		return nil
	}
	for i := range systems {
		for _, e := range systems[i].Ext {
			if e == ext {
				return &systems[i]
			}
		}
	}
	return nil
}
