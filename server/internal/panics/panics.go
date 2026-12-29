// Package panics finds where a program panicked, for the log.
package panics

import (
	"fmt"
	"runtime"
	"strings"
)

// Place names our function that panicked, with its file and line. Call it while recovering.
func Place() string {
	pcs := make([]uintptr, 32)
	frames := runtime.CallersFrames(pcs[:runtime.Callers(2, pcs)])
	panicked := false
	for {
		f, more := frames.Next()
		if panicked && strings.Contains(f.Function, "/merinde/server/") {
			return fmt.Sprintf("%s:%d", f.Function, f.Line)
		}
		panicked = panicked || strings.HasPrefix(f.Function, "runtime.")
		if !more {
			return "unknown"
		}
	}
}
