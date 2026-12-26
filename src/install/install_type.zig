/// What a product is, which decides where it installs for one user (`InstallLayout`).
pub const InstallType = enum {
    const Self = @This();
    /// Something people open: a macOS `.app`, a Windows program, a Linux desktop app.
    application,
    /// A command on `PATH`.
    binary,
    /// A program the system starts when the user logs in (a launchd agent, a
    /// logon task, a systemd user unit).
    login,
    /// A program the system starts at boot (a launchd daemon, a boot task, a
    /// systemd system unit), installed for the user it runs as.
    daemon,
};
