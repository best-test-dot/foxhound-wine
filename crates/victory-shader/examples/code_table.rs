//! Where programs read their own code as a constant table (`s_getpc_b64`),
//! to see how much of the code a translation carries as a table.
//!
//! `cargo run --release --example code_table -- <x.cdxil>...` lists each read;
//! `cargo run --release --example code_table -- --book <known-shaders.bin>`
//! goes over every shader a run has written down and prints, per program
//! that reads its code: the code's end (the last instruction's), the lowest
//! read without a computed term, the lowest with one, and the table's
//! dwords from the lowest read on and from the code's end on.
use victory_shader::resource::{CODE, Source};
use victory_shader::{Container, FourCC};

/// (byte offset, has a computed term) of each read of the code; the code's end.
fn reads(bytes: &[u8]) -> Vec<(String, usize, usize, Vec<(u32, bool)>)> {
    let mut out = Vec::new();
    let Ok(c) = Container::parse(bytes) else {
        return out;
    };
    let Some(dxil) = c
        .part(FourCC::DXIL)
        .or(c.part(FourCC::ACCC))
        .map(|p| p.data)
    else {
        return out;
    };
    let Ok(programs) = victory_shader::native_programs(dxil) else {
        return out;
    };
    for p in programs {
        let Ok(program) = victory_shader::spill::build(&p) else {
            continue;
        };
        let lanes = victory_shader::structure::structure(&program).ok();
        let Ok(res) = victory_shader::resource::track(&program, &p.layout, p.stage, lanes.as_ref())
        else {
            continue;
        };
        let mut r: Vec<(u32, bool)> = res
            .scalar
            .iter()
            .filter(|s| s.1.param == CODE)
            .map(|s| (s.1.offset, s.1.dynamic.is_some()))
            .collect();
        for d in &res.descriptors {
            for l in d.source.leaves() {
                if let Source::Built { address, .. } = l
                    && address.param == CODE
                {
                    r.push((address.offset, address.dynamic.is_some()));
                }
            }
        }
        if r.is_empty() {
            continue;
        }
        r.sort();
        let end = program
            .blocks
            .iter()
            .flat_map(|b| &b.insts)
            .map(|i| i.machine.offset + 4 * i.machine.words.len())
            .max()
            .unwrap_or(0);
        out.push((format!("{:?}", p.stage), p.code.len(), end, r));
    }
    out
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().is_some_and(|a| a == "--book") {
        let bytes = std::fs::read(&args[1]).expect("read");
        let mut at = 0;
        while at + 37 <= bytes.len() {
            let len = u32::from_le_bytes(bytes[at + 33..at + 37].try_into().unwrap()) as usize;
            let Some(container) = bytes.get(at + 37..at + 37 + len) else {
                break;
            };
            let hash = blake3::hash(container).to_hex()[..16].to_owned();
            for (stage, code, end, r) in reads(container) {
                let low_const = r.iter().filter(|x| !x.1).map(|x| x.0).min();
                let low_dyn = r.iter().filter(|x| x.1).map(|x| x.0).min();
                let low = r[0].0 as usize;
                println!(
                    "{hash} {stage} code={code} end={end} low_const={} low_dyn={} now={} new={}",
                    low_const.map_or("-".into(), |x| x.to_string()),
                    low_dyn.map_or("-".into(), |x| x.to_string()),
                    code.saturating_sub(low).div_ceil(4),
                    code.saturating_sub(low_const.map_or(end, |c| (c as usize).min(end)))
                        .div_ceil(4),
                );
            }
            at += 37 + len;
        }
        return;
    }
    for path in args {
        let bytes = std::fs::read(&path).expect("read");
        for (stage, code, end, r) in reads(&bytes) {
            println!(
                "{path}: {stage} code {code} bytes, instructions end at {end:#x}, {} reads of the code",
                r.len()
            );
            for (o, dynamic) in &r {
                println!("  {o:#x} dynamic={dynamic}");
            }
        }
    }
}
