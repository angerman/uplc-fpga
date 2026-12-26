(program 1.1.0
  [[[[(lam beneficiary (lam deadline (lam signer (lam now
        (force [(force (builtin ifThenElse))
          [(builtin equalsByteString) beneficiary signer]
          (delay
            (force [(force (builtin ifThenElse))
              [(builtin lessThanEqualsInteger) deadline now]
              (delay (con unit ()))
              (delay (error))]))
          (delay (error))])))))
      (con bytestring #aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)]
     (con integer 1700000000)]
    (con bytestring #aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)]
   (con integer 1699999999)])
