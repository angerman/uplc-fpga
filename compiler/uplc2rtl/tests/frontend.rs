use std::fs;
use uplc2rtl::{decode, parse};
#[test]
fn corpus_alpha_equivalence() {
    let mut pairs = 0;
    for entry in fs::read_dir("../../examples").unwrap() {
        let path = entry.unwrap().path();
        if path.extension().is_some_and(|x| x == "flat") {
            assert!(path.with_extension("uplc").exists());
            continue;
        }
        if !path.extension().is_some_and(|x| x == "uplc") {
            continue;
        }
        let text =
            parse(&fs::read_to_string(&path).unwrap()).unwrap_or_else(|e| panic!("{path:?}: {e}"));
        let bytes = fs::read(path.with_extension("flat")).unwrap();
        let flat = decode(&bytes).unwrap_or_else(|e| panic!("{path:?}: {e}"));
        assert_eq!(text, flat, "{path:?}");
        for n in 0..bytes.len() {
            assert!(decode(&bytes[..n]).is_err())
        }
        pairs += 1
    }
    assert!(pairs >= 30);
}
