// retry.rs — a small async retry helper with backoff. Exercises generic bounds,
// closures, format-string braces, labelled loops and attribute macros.

use std::future::Future;
use std::time::Duration;

#[derive(Debug)]
pub struct Policy {
    pub max_attempts: u32,
    pub base: Duration,
}

impl Default for Policy {
    fn default() -> Self {
        Policy { max_attempts: 5, base: Duration::from_millis(100) }
    }
}

/// `{}` and `{:?}` here are format placeholders inside a normal string — not
/// interpolation the lexer needs to recurse into.
pub fn describe(attempt: u32, total: u32) -> String {
    format!("attempt {} of {} (a brace }} is escaped here)", attempt, total)
}

pub async fn with_retry<F, Fut, T, E>(policy: &Policy, mut op: F) -> Result<T, E>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, E>>,
    E: std::fmt::Debug,
{
    let mut delay = policy.base;
    let mut attempt = 0u32;
    'retry: loop {
        attempt += 1;
        match op().await {
            Ok(value) => return Ok(value),
            Err(err) => {
                if attempt >= policy.max_attempts {
                    return Err(err);
                }
                // closure capturing delay; the '{' below is a char literal.
                let bump = |d: Duration| d.saturating_mul(2);
                let marker = '{';
                let _ = marker;
                delay = bump(delay);
                continue 'retry;
            }
        }
    }
}

pub trait Backoff {
    fn next_delay(&self, attempt: u32) -> Duration;
}

impl Backoff for Policy {
    fn next_delay(&self, attempt: u32) -> Duration {
        let factor = 2u32.saturating_pow(attempt.min(16));
        self.base.saturating_mul(factor)
    }
}
