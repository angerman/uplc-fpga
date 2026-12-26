(program 1.1.0
  [(lam z
    [[[z (lam self (lam a (lam b
      (force [(force (builtin ifThenElse))
        [(builtin equalsInteger) b (con integer 0)]
        (delay a)
        (delay [[self b] [(builtin modInteger) a b]])]))))]
      (con integer 48)]
     (con integer 18)])
   (lam f [(lam x [f (lam v [[x x] v])]) (lam x [f (lam v [[x x] v])])])])
