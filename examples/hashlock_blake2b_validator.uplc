(program 1.1.0
  (lam expected_hash (lam preimage
    (force [(force (builtin ifThenElse))
      [(builtin equalsByteString) [(builtin blake2b_256) preimage] expected_hash]
      (delay (con unit ()))
      (delay (error))]))))
