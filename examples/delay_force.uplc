(program 1.1.0
  (force [(force (builtin ifThenElse))
    [(builtin lessThanInteger) (con integer 3) (con integer 5)]
    (delay [(builtin addInteger) (con integer 40) (con integer 2)])
    (delay (error))]))
