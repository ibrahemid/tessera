package account

import "errors"

// MaxPerInput is the most accounts one input may yield; a parse fails at the
// next one (spec/otpauth.md "Input limits").
const MaxPerInput = 100000

// ErrTooMany is the error of a parse that meets an account past MaxPerInput.
var ErrTooMany = errors.New("input has more than 100000 accounts")
