fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    std::process::exit(ci_example_core::main(
        "ci-example-server",
        env!("CARGO_PKG_VERSION"),
        env!("CI_EXAMPLE_COMMIT"),
        &args,
    ));
}
