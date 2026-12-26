(program 1.1.0
  [[[[[[[[(lam seller (lam buyer (lam price (lam signer (lam paid (lam action (lam deadline (lam now
            (force [(force (builtin ifThenElse))
              [(builtin equalsInteger) action (con integer 0)]
              (delay
                (force [(force (builtin ifThenElse))
                  [(builtin equalsByteString) seller signer]
                  (delay
                    (force [(force (builtin ifThenElse))
                      [(builtin lessThanEqualsInteger) price paid]
                      (delay (con unit ()))
                      (delay (error))]))
                  (delay (error))]))
              (delay
                (force [(force (builtin ifThenElse))
                  [(builtin equalsInteger) action (con integer 1)]
                  (delay
                    (force [(force (builtin ifThenElse))
                      [(builtin equalsByteString) buyer signer]
                      (delay
                        (force [(force (builtin ifThenElse))
                          [(builtin lessThanEqualsInteger) deadline now]
                          (delay (con unit ()))
                          (delay (error))]))
                      (delay (error))]))
                  (delay (error))]))])))))))))
          (con bytestring #11111111111111111111111111111111111111111111111111111111)]
         (con bytestring #22222222222222222222222222222222222222222222222222222222)]
        (con integer 5000000)]
       (con bytestring #11111111111111111111111111111111111111111111111111111111)]
      (con integer 4999999)]
     (con integer 0)]
    (con integer 1700001000)]
   (con integer 1700000500)])
