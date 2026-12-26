(program 1.1.0
  [(lam d1
    [(lam d2
      (force [(force (builtin ifThenElse))
        [(builtin equalsData) d1 d2]
        (delay
          [(builtin addInteger)
            [(builtin unIData)
              [(force (builtin headList))
                [(force (force (builtin sndPair))) [(builtin unConstrData) d1]]]]
            [(builtin lengthOfByteString) [(builtin serialiseData) d1]]])
        (delay (error))]))
     [(builtin constrData)
       (con integer 1)
       [[(force (builtin mkCons)) [(builtin iData) (con integer 42)]]
        [[(force (builtin mkCons)) [(builtin bData) (con bytestring #cafe)]]
         [(builtin mkNilData) (con unit ())]]]]])
   (con data (Constr 1 [(I 42), (B #cafe)]))])
