# probe

Concurrent TCP ping, gaming burst probe (avg/min/max RTT, jitter = mean
absolute RTT difference, loss %), gaming ranking (loss → jitter → RTT), and
Real Delay via a `RealDelayer` (sing-box ephemeral URLTest). Without the
engine linked, Real Delay returns structured `real_delay_unavailable` —
never a fabricated number.
