import ShelloSSH
import ShelloTmux

/// A server that allows one session a connection (`MaxSessions 1`) refuses the next channel for a
/// moment after the last one closed: OpenSSH lets go of a closed session only once it has handled
/// what came with the close, which can include the next channel's request. So a channel opened just
/// after another, as a tab's shell after the hidden channels that checked its tmux, is asked for
/// again after a pause, a few times, before the refusal counts.
enum ChannelRefusals {
    /// How often a refused channel is asked for again.
    static let retries = 3
    /// How long Shello waits before it asks again.
    static let pause = Duration.milliseconds(200)

    /// What `open` returns, asked for again after `pause`, with `sleep`, each time the server refused
    /// it, up to `retries` times.
    static func retrying<Value>(
        sleep: @Sendable (Duration) async throws -> Void, isolation: isolated (any Actor)? = #isolation,
        _ open: () async throws -> Value
    ) async throws -> Value {
        var refusals = 0
        while true {
            do {
                return try await open()
            } catch SSHError.channelRefused where refusals < retries {
                refusals += 1
                try await sleep(pause)
            }
        }
    }
}

/// Hidden channels of a connection whose server may refuse a channel for a moment after the last
/// one closed (`ChannelRefusals`): each refused one is asked for again. Not for a connection whose
/// shell is open, where a server that allows one session a connection refuses every hidden channel.
struct RetryingChannels: HiddenChannels {
    let channels: any HiddenChannels
    let sleep: @Sendable (Duration) async throws -> Void

    func run(_ command: String) async throws -> SSHCommandResult {
        try await ChannelRefusals.retrying(sleep: sleep) { try await channels.run(command) }
    }
}
