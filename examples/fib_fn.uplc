(program 1.1.0
  (lam n
    [(lam z
      [[[[z (lam self (lam k (lam a (lam b
        (force [(force (builtin ifThenElse))
          [(builtin equalsInteger) k (con integer 0)]
          (delay a)
          (delay [[[self [(builtin subtractInteger) k (con integer 1)]] b]
                  [(builtin addInteger) a b]])])))))]
        n]
       (con integer 0)]
      (con integer 1)])
     (lam f [(lam x [f (lam v [[x x] v])]) (lam x [f (lam v [[x x] v])])])]))
