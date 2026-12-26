(program 1.1.0
  [(lam p
    [(lam xs
      [(force (builtin chooseUnit))
        (con unit ())
        [(force (builtin trace))
          (con string "ok")
          [(builtin addInteger)
            [(force (force (builtin fstPair))) p]
            [(builtin addInteger)
              [(force (force (builtin sndPair))) p]
              [(force (force (builtin chooseList)))
                [(force (builtin tailList)) xs]
                (con integer 999)
                [(builtin addInteger)
                  [(force (builtin headList)) xs]
                  (force [(force (builtin ifThenElse))
                    [(force (builtin nullList)) [(force (builtin tailList)) [(force (builtin tailList)) xs]]]
                    (delay [(force (builtin headList)) [(force (builtin tailList)) xs]])
                    (delay (con integer 0))])]]]]]])
     (con (list integer) [10, 20])])
   (con (pair integer integer) (7, 5))])
