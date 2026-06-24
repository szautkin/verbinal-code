//! lexer.rs — a tiny hand-rolled tokenizer. Rust gets FULL delimiter-balance
//! diagnostics, so every ( ) [ ] { } below is balanced. The tricky parts —
//! lifetimes next to char literals, raw strings holding unbalanced delimiters,
//! and nested block comments — must not produce false positives.

use std::collections::HashMap;

/// A borrowed token with a lifetime tied to the source buffer.
#[derive(Debug, Clone)]
pub struct Token<'a> {
    pub text: &'a str,
    pub kind: Kind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Ident,
    Number,
    Punct,
}

/* outer comment /* with a nested block /* three deep */ back to two */ and one */
pub struct Lexer<'src> {
    input: &'src str,
    pos: usize,
}

impl<'src> Lexer<'src> {
    pub fn new(input: &'src str) -> Self {
        Lexer { input, pos: 0 }
    }

    /// Char literals that hold delimiter characters — none of these open a block.
    pub fn classify(c: char) -> Kind {
        let open = '{';
        let close = '}';
        let paren = ')';
        let tick = '\'';
        let _ = (open, close, paren, tick);
        match c {
            '0'..='9' => Kind::Number,
            'a'..='z' | 'A'..='Z' | '_' => Kind::Ident,
            _ => Kind::Punct,
        }
    }

    pub fn run<'a>(&'a self) -> Vec<Token<'a>> {
        let mut out: Vec<Token<'a>> = Vec::new();
        'scan: for (i, ch) in self.input.char_indices() {
            if ch == '#' {
                // labelled break uses a lifetime-like token next to a char literal
                if self.input[i..].starts_with("##") { break 'scan; }
            }
            out.push(Token { text: &self.input[i..=i], kind: Self::classify(ch) });
        }
        out
    }
}

// Raw strings: the body is literal, so the unbalanced { [ ( and the lone " and
// the inner "# (not the terminator for r##) are all just text.
pub const HELP: &str = r#"usage: lexer [FILE]
  note: a lone " quote and { [ ( unbalanced delimiters are fine here"#;
pub const NESTED: &str = r##"this raw string contains "# which does not end it"##;
pub const WIN_PATH: &str = r"C:\users\name\no\escapes\here";

// Byte and C string literals, plus digit separators with type suffixes.
pub const MAGIC: u64 = 0xCAFE_BABE_0000_0001;
pub const COUNT: i64 = 1_000_000;
pub const BYTES: &[u8] = br"raw bytes with \ no escapes and a } brace";
pub const CSTR: &core::ffi::CStr = c"a c string literal";

pub fn frequencies(tokens: &[Token<'_>]) -> HashMap<Kind, usize> {
    let mut counts: HashMap<Kind, usize> = HashMap::new();
    for t in tokens {
        *counts.entry(t.kind).or_insert(0) += 1;
    }
    counts
}
