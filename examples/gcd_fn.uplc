(program 1.1.0
  (lam a (lam b
    [(lam z
      [[[z (lam self (lam x (lam y
        (force [(force (builtin ifThenElse))
          [(builtin equalsInteger) y (con integer 0)]
          (delay x)
          (delay [[self y] [(builtin modInteger) x y]])]))))]
        a]
       b])
     (lam f [(lam x [f (lam v [[x x] v])]) (lam x [f (lam v [[x x] v])])])])))
