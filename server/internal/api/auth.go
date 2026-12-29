package api

import (
	"net/http"

	"github.com/traista-eugen/merinde/server/internal/auth"
)

// authBody is plenty for an email and a password, or for Apple's token.
const authBody = 16 << 10

type user struct {
	ID    string  `json:"id"`
	Email *string `json:"email"`
}

func userJSON(u auth.User) user { return user{ID: u.ID.String(), Email: u.Email} }

type signedIn struct {
	// Token goes into the header "Authorization: Bearer <token>" of every request.
	Token string `json:"token"`
	User  user   `json:"user"`
}

type emailAndPassword struct {
	Email    string `json:"email"`
	Password string `json:"password"`
}

func (s *api) signIn(w http.ResponseWriter, r *http.Request) error {
	var body emailAndPassword
	if err := readJSON(w, r, authBody, &body); err != nil {
		return err
	}
	if body.Email == "" || body.Password == "" {
		return invalid("email and password are needed.")
	}
	token, u, err := s.auth.SignIn(r.Context(), body.Email, body.Password, address(r))
	if err != nil {
		return err
	}
	writeJSON(w, http.StatusOK, signedIn{token, userJSON(u)})
	return nil
}

func (s *api) signInWithApple(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		IdentityToken string `json:"identity_token"`
		// Nonce is the one the app made; Apple got its SHA-256.
		Nonce string `json:"nonce"`
	}
	if err := readJSON(w, r, authBody, &body); err != nil {
		return err
	}
	if body.IdentityToken == "" || body.Nonce == "" {
		return invalid("identity_token and nonce are needed.")
	}
	token, u, err := s.auth.SignInWithApple(r.Context(), body.IdentityToken, body.Nonce, address(r))
	if err != nil {
		return err
	}
	writeJSON(w, http.StatusOK, signedIn{token, userJSON(u)})
	return nil
}

func (s *api) signUp(w http.ResponseWriter, r *http.Request) error {
	return s.auth.SignUp(address(r))
}

func (s *api) signOut(w http.ResponseWriter, r *http.Request) error {
	token, ok := bearer(r)
	if !ok {
		return auth.ErrNotSignedIn
	}
	if err := s.auth.SignOut(r.Context(), token); err != nil {
		return err
	}
	w.WriteHeader(http.StatusNoContent)
	return nil
}

func (s *api) me(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	writeJSON(w, http.StatusOK, userJSON(session.User))
	return nil
}
