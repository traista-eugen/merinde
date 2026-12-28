package db

import "github.com/jackc/pgx/v5/pgxpool"

// Requests is the pool AsUser takes its connections from.
func Requests(d *DB) *pgxpool.Pool { return d.requests }
