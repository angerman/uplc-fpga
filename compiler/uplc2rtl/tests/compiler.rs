use uplc2rtl::{compile_file, compile_source, CompileError, Options, Ty};
fn example(name: &str) -> uplc2rtl::Output {
    let opts = Options {
        name: name.into(),
        ..Options::default()
    };
    let build = |fmt: &str| compile_file(format!("../../examples/{name}.{fmt}"), &opts).unwrap();
    let rtl = build("uplc");
    let flat = build("flat");
    assert_eq!(rtl.core, flat.core);
    assert_eq!(rtl.manifest, flat.manifest);
    rtl
}
#[test]
fn specialized_devices() {
    for name in [
        "fib_fn",
        "sum_to_fn",
        "vesting_validator",
        "escrow_validator",
    ] {
        let rtl = example(name);
        assert!(rtl.files.is_empty());
        for part in [
            "sha256_core",
            "blake2b_core",
            "keccak_core",
            "crypto_xip_coproc",
            "bigint_alu",
            "_divider",
            "_multiply",
        ] {
            assert!(!rtl.core.contains(part), "{name} has {part}")
        }
    }
    for (hash, other) in [("sha256", "blake2b"), ("blake2b", "sha256")] {
        let rtl = example(&format!("hashlock_{hash}_validator"));
        assert_eq!(rtl.files, [format!("hw/crypto/{hash}_core.v")]);
        assert!(rtl.core.contains(&format!("{hash}_core hash_")));
        for part in [
            other,
            "keccak_core",
            "crypto_xip_coproc",
            "bigint_alu",
            "_divider",
            "_multiply",
        ] {
            assert!(!rtl.core.contains(part))
        }
    }
    assert!(example("gcd_fn").core.contains("_divider"));
    assert!(example("factorial_fn").core.contains("_multiply"));
    let big = example("bigint_divmod");
    assert_eq!(big.result, Some(Ty::BigInt));
    assert_eq!(big.files, ["hw/crypto/bigint_alu.v"]);
}
#[test]
fn fail_closed() {
    let opts = Options::default();
    for name in ["fib10_rec", "higher_order"] {
        for fmt in ["uplc", "flat"] {
            assert!(matches!(
                compile_file(format!("../../examples/{name}.{fmt}"), &opts),
                Err(CompileError::UnsupportedConstruct(_))
            ))
        }
    }
    for expr in [
        "(lam f [f (con integer 1)])",
        "(delay (error))",
        "(lam x (con unit ()))",
        "(force (con integer 0))",
        "[(builtin addInteger) (con bool True) (con integer 1)]",
    ] {
        assert!(matches!(
            compile_source(format!("(program 1.0.0 {expr})"), &opts),
            Err(CompileError::UnsupportedConstruct(_))
        ))
    }
    for name in ["missing", "trace", "equalsString"] {
        assert!(matches!(
            compile_source(format!("(program 1.0.0 (builtin {name}))"), &opts),
            Err(CompileError::UnsupportedBuiltin { .. })
        ))
    }
}
#[test]
fn xip_is_opt_in() {
    for tag in [19, 21, 52, 53, 71, 86]
        .into_iter()
        .chain(54..=70)
        .chain(224..=228)
    {
        let name = uplc2rtl::ast::builtin_name(tag).unwrap();
        let args = match tag {
            21 | 52 | 53 | 224..=228 => 3,
            54 | 56 | 57 | 60 | 61 | 63 | 64 | 67..=70 => 2,
            _ => 1,
        };
        let mut expr = format!(
            "[(builtin {name}){}]",
            (0..args).map(|i| format!(" p{i}")).collect::<String>()
        );
        for i in (0..args).rev() {
            expr = format!("(lam p{i} {expr})")
        }
        let text = format!("(program 1.1.0 {expr})");
        let mut opts = Options::default();
        assert_eq!(
            compile_source(&text, &opts).unwrap_err().to_string(),
            format!("UNSUPPORTED_BUILTIN({name}, tag={tag})")
        );
        opts.enable_xip = true;
        if matches!(tag, 68..=70 | 224..=228) {
            let err = compile_source(&text, &opts).unwrap_err();
            assert!(matches!(err, CompileError::UnsupportedBuiltin { .. }));
            assert_eq!(
                err.to_string(),
                format!("UNSUPPORTED_BUILTIN({name}, tag={tag})")
            );
            continue;
        }
        let rtl = compile_source(&text, &opts).unwrap();
        assert!(rtl.core.contains("crypto_xip_coproc #("));
        assert!(rtl.core.contains(&format!("xip_id = 8'd{tag};")));
        assert!(rtl.top.contains("SPI_IO1"));
        assert!(rtl.manifest.contains("\"caps\": 266,")); // args, bytes, XIP
        assert!(!rtl.core.contains("keccak_core"));
    }
}
#[test]
fn direct_z_variants() {
    let half = "(lam x [f (lam v [[x x] v])])";
    for left in [half, "(lam y [y y])"] {
        let source=format!("(program 1.0.0 [(lam f [{left} {half}]) (lam self (lam x (force [(force (builtin ifThenElse)) [(builtin equalsInteger) x (con integer 0)] (delay x) (delay [self [(builtin subtractInteger) x (con integer 1)]]) ]))) (con integer 3)])");
        let rtl = compile_source(source, &Options::default()).unwrap();
        assert_eq!(rtl.result, Some(Ty::Int64));
        assert_eq!(rtl.used.into_iter().collect::<Vec<_>>(), [1, 7, 26]);
    }
}

#[test]
fn reject_bigint_parameter() {
    let src = "(program 1.0.0 (lam b (lam x [(force (builtin ifThenElse)) b x (con integer 9223372036854775808)])))";
    assert!(matches!(compile_source(src, &Options::default()),
        Err(CompileError::UnsupportedConstruct(s)) if s.contains("BigInt") && s.contains("parameter")));
}

#[test]
fn bytestring_parameter_widths() {
    for n in [0, 1, 32, 33, 64, 65, 255, 256] {
        let src = format!("(program 1.0.0 (lam b (lam x [(force (builtin ifThenElse)) b x (con bytestring #{})])))", "ab".repeat(n));
        let rtl = compile_source(src, &Options::default()).unwrap();
        assert_eq!(rtl.params, [Ty::Bool, Ty::ByteString(n)]);
        assert_eq!(rtl.result, Some(Ty::ByteString(n)));
    }
}
