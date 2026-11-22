#[derive(Debug, Eq, PartialEq)]
pub(crate) enum Admission {
    Write,
    Stale,
    AlreadyEntered,
}

#[derive(Debug, Eq, PartialEq)]
pub(crate) enum Completion {
    Forward,
    Consume,
    ConsumeAndInvalidate,
}

pub(crate) enum Receipt {
    Untouched,
    Applied,
}

enum State {
    Waiting,
    Entered,
    Finished(Receipt),
}

pub(crate) struct Attempt {
    epoch: u64,
    state: State,
}

impl Attempt {
    pub fn new(epoch: u64) -> Self {
        Self {
            epoch,
            state: State::Waiting,
        }
    }

    pub fn enter_write(&mut self, current_epoch: u64) -> Admission {
        if !matches!(self.state, State::Waiting) {
            return Admission::AlreadyEntered;
        }
        if self.epoch != current_epoch {
            self.state = State::Finished(Receipt::Untouched);
            return Admission::Stale;
        }
        self.state = State::Entered;
        Admission::Write
    }

    pub fn record(&mut self, receipt: Receipt) {
        if matches!(self.state, State::Entered) {
            self.state = State::Finished(receipt);
        }
    }

    pub fn finish(self) -> Completion {
        match self.state {
            State::Waiting | State::Finished(Receipt::Untouched) => Completion::Forward,
            State::Entered => Completion::ConsumeAndInvalidate,
            State::Finished(Receipt::Applied) => Completion::Consume,
        }
    }
}
