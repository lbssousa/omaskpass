use nix::sys::mman::{MlockAllFlags, mlockall};
use nix::sys::prctl;
use nix::sys::resource::{Resource, getrlimit, setrlimit};

/// Keeps the passphrase out of swap and core dumps, and other processes
/// from attaching to us. Best effort: a low RLIMIT_MEMLOCK only loses the
/// swap guarantee.
pub fn harden() {
    let _ = prctl::set_dumpable(false);
    let _ = mlockall(MlockAllFlags::MCL_CURRENT | MlockAllFlags::MCL_FUTURE);
}

/// Keeps the programs started from here on (secret-tool,
/// ssh-keygen) from dumping core:
/// being non-dumpable doesn't survive exec, but resource limits do. The limit
/// is 1 byte because the kernel still pipes a core to systemd-coredump when it
/// is 0, and refuses to at 1. Best effort, as above.
pub fn forbid_child_core_dumps() {
    if let Ok((_, hard)) = getrlimit(Resource::RLIMIT_CORE) {
        let _ = setrlimit(Resource::RLIMIT_CORE, hard.min(1), hard);
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn makes_the_process_non_dumpable() {
        super::harden();
        assert!(!nix::sys::prctl::get_dumpable().unwrap());
    }
}
