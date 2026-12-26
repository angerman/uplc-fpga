(program 1.1.0
  [(lam twice
    [(lam addk
      [[twice [addk (con integer 3)]] (con integer 10)])
     (lam k (lam x [(builtin addInteger) x k]))])
   (lam f (lam x [f [f x]]))])
