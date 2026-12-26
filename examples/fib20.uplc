(program 1.1.0
  [(lam z
    [[[[z (lam self (lam n (lam a (lam b
      (force [(force (builtin ifThenElse))
        [(builtin equalsInteger) n (con integer 0)]
        (delay a)
        (delay [[[self [(builtin subtractInteger) n (con integer 1)]] b]
                [(builtin addInteger) a b]])])))))]
      (con integer 20)]
     (con integer 0)]
    (con integer 1)])
   (lam f [(lam x [f (lam v [[x x] v])]) (lam x [f (lam v [[x x] v])])])])
