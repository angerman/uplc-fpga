(program 1.1.0
  (force [(force (builtin ifThenElse))
    [(builtin equalsByteString)
      [(builtin sha2_256) (con bytestring #616263)]
      (con bytestring #ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad)]
    (delay
      (force [(force (builtin ifThenElse))
        [(builtin equalsByteString)
          [(builtin blake2b_256) (con bytestring #616263)]
          (con bytestring #bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319)]
        (delay
          (force [(force (builtin ifThenElse))
            [(builtin equalsByteString)
              [(builtin blake2b_224) (con bytestring #616263)]
              (con bytestring #9bd237b02a29e43bdd6738afa5b53ff0eee178d6210b618e4511aec8)]
            (delay (con integer 1))
            (delay (error))]))
        (delay (error))]))
    (delay (error))]))
