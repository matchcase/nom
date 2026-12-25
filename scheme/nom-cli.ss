#!r6rs
(import (chezscheme) (nom cli))
(cli-main (cdr (command-line)))
