use std::fmt;

/// Process exit codes documented in docs/cli.md.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ExitCode {
    Ok = 0,
    Error = 1,
    Usage = 2,
    NoDevice = 3,
    Security = 4,
    Transfer = 5,
}

#[derive(Debug)]
pub struct CliError {
    pub code: ExitCode,
    pub message: String,
}

impl CliError {
    pub fn new(code: ExitCode, message: impl Into<String>) -> Self {
        Self { code, message: message.into() }
    }

    pub fn error(message: impl Into<String>) -> Self {
        Self::new(ExitCode::Error, message)
    }

    pub fn usage(message: impl Into<String>) -> Self {
        Self::new(ExitCode::Usage, message)
    }

    pub fn no_device(message: impl Into<String>) -> Self {
        Self::new(ExitCode::NoDevice, message)
    }

    pub fn security(message: impl Into<String>) -> Self {
        Self::new(ExitCode::Security, message)
    }

    pub fn transfer(message: impl Into<String>) -> Self {
        Self::new(ExitCode::Transfer, message)
    }
}

impl fmt::Display for CliError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for CliError {}
