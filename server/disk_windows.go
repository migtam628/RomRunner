//go:build windows

package main

func diskSpace(dir string) (free, total uint64) { return 0, 0 }
