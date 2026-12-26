(program 1.1.0
  [(lam joined
    [(lam sliced
      (force [(force (builtin ifThenElse))
        [(builtin equalsByteString) sliced (con bytestring #deadbeef)]
        (delay [(builtin addInteger)
          [(builtin lengthOfByteString) joined]
          [(builtin indexByteString) joined (con integer 2)]])
        (delay (error))]))
     [[[(builtin sliceByteString) (con integer 1)] (con integer 4)] joined]])
   [(builtin appendByteString) (con bytestring #01dead) (con bytestring #beef02)]])
