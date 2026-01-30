//! API key credential management.
//!
//! Handles loading API keys from environment variables for different
//! AI providers.

const std = @import("std");
const Provider = @import("provider.zig").Provider;

/// Credentials for AI API access.
pub const Credentials = struct {
    api_key: ?[]const u8,

    /// Attempts to load credentials for the given provider from environment variables.
    pub fn loadFromEnv(provider: Provider) Credentials {
        const env_var = provider.apiKeyEnvVar() orelse return .{ .api_key = null };
        const key = std.posix.getenv(env_var);
        return .{ .api_key = key };
    }

    /// Returns true if valid credentials are available.
    pub fn isValid(self: Credentials, provider: Provider) bool {
        if (!provider.requiresApiKey()) return true;
        return self.api_key != null and self.api_key.?.len > 0;
    }

    /// Returns the API key, or null if not available.
    pub fn getApiKey(self: Credentials) ?[]const u8 {
        return self.api_key;
    }
};

test "credentials for ollama" {
    const testing = std.testing;

    const creds = Credentials.loadFromEnv(.ollama);
    try testing.expect(creds.isValid(.ollama));
}

test "credentials validation" {
    const testing = std.testing;

    const empty_creds = Credentials{ .api_key = null };
    try testing.expect(!empty_creds.isValid(.openai));
    try testing.expect(!empty_creds.isValid(.anthropic));
    try testing.expect(empty_creds.isValid(.ollama));

    const valid_creds = Credentials{ .api_key = "test-key" };
    try testing.expect(valid_creds.isValid(.openai));
    try testing.expect(valid_creds.isValid(.anthropic));
}
