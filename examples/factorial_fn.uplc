(program 1.1.0
  (lam n
    [(lam z
      [[[z (lam self (lam k (lam acc
        (force [(force (builtin ifThenElse))
          [(builtin lessThanEqualsInteger) k (con integer 1)]
          (delay acc)
          (delay [[self [(builtin subtractInteger) k (con integer 1)]]
                  [(builtin multiplyInteger) acc k]])]))))]
        n]
       (con integer 1)])
     (lam f [(lam x [f (lam v [[x x] v])]) (lam x [f (lam v [[x x] v])])])]))
