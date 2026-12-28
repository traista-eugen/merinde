// Package migrations holds the SQL files, so they travel inside the program.
package migrations

import "embed"

//go:embed *.sql
var Files embed.FS
