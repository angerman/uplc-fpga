(program 1.1.0
  [(lam z
    [[[z (lam self (lam n (lam acc
      (force [(force (builtin ifThenElse))
        [(builtin lessThanEqualsInteger) n (con integer 0)]
        (delay acc)
        (delay [[self [(builtin subtractInteger) n (con integer 1)]]
                [(builtin addInteger) acc n]])]))))]
      (con integer 100)]
     (con integer 0)])
   (lam f [(lam x [f (lam v [[x x] v])]) (lam x [f (lam v [[x x] v])])])])
