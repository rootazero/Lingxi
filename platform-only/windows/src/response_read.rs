#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PendingRead {
    CloseSuccess,
    TooLarge,
    ReadAgain,
}

pub(crate) fn after_read(
    received: usize,
    incoming: usize,
    content_length: Option<usize>,
    limit: usize,
) -> PendingRead {
    if incoming > limit.saturating_sub(received) {
        return PendingRead::TooLarge;
    }
    let total = received + incoming;
    if incoming == 0 || content_length.is_some_and(|length| total >= length) {
        PendingRead::CloseSuccess
    } else {
        PendingRead::ReadAgain
    }
}

#[cfg(test)]
mod tests {
    use super::PendingRead::*;
    use super::*;

    #[test]
    fn unknown_length_needs_eof_at_the_limit() {
        for limit in [
            crate::cloud_check::response_limit(false),
            crate::cloud_check::response_limit(true),
        ] {
            assert_eq!(after_read(limit - 1, 1, None, limit), ReadAgain);
            assert_eq!(after_read(limit, 0, None, limit), CloseSuccess);
            assert_eq!(after_read(limit, 1, None, limit), TooLarge);
            assert_eq!(after_read(limit - 1, 2, None, limit), TooLarge);
            assert_eq!(after_read(limit - 1, 1, Some(limit), limit), CloseSuccess);
            assert_eq!(after_read(5, 0, None, limit), CloseSuccess);
        }
    }
}
