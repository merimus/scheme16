(define-library (scheme file)
  (export call-with-input-file
          call-with-output-file
          with-input-from-file
          with-output-to-file
          open-binary-input-file
          open-binary-output-file
          file-exists?
          delete-file)
  (import (scheme base)
          (scheme read))
  (include "file.scm"))
