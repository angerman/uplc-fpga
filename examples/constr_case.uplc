(program 1.1.0
  (case (constr 1 (con integer 17) (con integer 25))
    (lam a (lam b [(builtin subtractInteger) a b]))
    (lam a (lam b [(builtin addInteger) a b]))
    (lam a (lam b [(builtin multiplyInteger) a b]))))
