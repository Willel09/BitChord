//! Cancellation + per-stage and overall deadlines.

use std::{
    future::Future,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

use rootcause::prelude::*;

use crate::errors::BcError;

#[derive(Clone)]
pub struct Guard {
    cancel: Arc<AtomicBool>,
    deadline: Instant,
}

impl Guard {
    pub fn new(cancel: Arc<AtomicBool>, overall: Duration) -> Self {
        Self { cancel, deadline: Instant::now() + overall }
    }

    /// No cancellation source, generous deadline (interactive Mac setup).
    pub fn unlimited() -> Self {
        Self::new(Arc::new(AtomicBool::new(false)), Duration::from_secs(24 * 3600))
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancel.load(Ordering::SeqCst)
    }

    /// Fails if cancelled or past the overall deadline.
    pub fn check(&self) -> Result<(), Report> {
        if self.is_cancelled() {
            bail!(BcError::Cancelled);
        }
        if Instant::now() >= self.deadline {
            bail!(BcError::Timeout("the whole refresh".into()));
        }
        Ok(())
    }

    fn remaining(&self, limit: Duration) -> Duration {
        limit.min(self.deadline.saturating_duration_since(Instant::now()))
    }

    async fn cancelled(&self) {
        while !self.is_cancelled() {
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
    }

    /// Runs one stage: cancellable, bounded by `limit` and the overall deadline.
    pub async fn stage<T, F>(&self, what: &str, limit: Duration, fut: F) -> Result<T, Report>
    where
        F: Future<Output = Result<T, Report>>,
    {
        self.check()?;
        let limit = self.remaining(limit);
        tokio::select! {
            r = tokio::time::timeout(limit, fut) => match r {
                Ok(r) => r,
                Err(_) => Err(report!(BcError::Timeout(what.into())).into_dynamic()),
            },
            _ = self.cancelled() => Err(report!(BcError::Cancelled).into_dynamic()),
        }
    }

    /// Like [`Self::stage`] but not interruptible once started (the install
    /// itself: dropping installd's connection midway helps nobody).
    pub async fn stage_uncancellable<T, F>(&self, what: &str, limit: Duration, fut: F) -> Result<T, Report>
    where
        F: Future<Output = Result<T, Report>>,
    {
        self.check()?;
        match tokio::time::timeout(self.remaining(limit), fut).await {
            Ok(r) => r,
            Err(_) => Err(report!(BcError::Timeout(what.into())).into_dynamic()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn timeouts_and_cancel() {
        let flag = Arc::new(AtomicBool::new(false));
        let g = Guard::new(flag.clone(), Duration::from_secs(5));
        let r: Result<(), Report> = g
            .stage("waiting", Duration::from_millis(50), async {
                tokio::time::sleep(Duration::from_secs(2)).await;
                Ok(())
            })
            .await;
        assert!(format!("{}", r.unwrap_err()).contains("Timed out while waiting"));

        let f2 = flag.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_millis(100)).await;
            f2.store(true, Ordering::SeqCst);
        });
        let r: Result<(), Report> = g
            .stage("x", Duration::from_secs(3), async {
                tokio::time::sleep(Duration::from_secs(2)).await;
                Ok(())
            })
            .await;
        assert!(matches!(crate::errors::facts(&r.unwrap_err()).own, Some(BcError::Cancelled)));
        assert!(g.check().is_err());

        let g = Guard::new(Arc::new(AtomicBool::new(false)), Duration::from_millis(0));
        assert!(g.check().is_err());
        assert_eq!(g.stage("y", Duration::from_secs(1), async { Ok(1) }).await.ok(), None);
    }
}
