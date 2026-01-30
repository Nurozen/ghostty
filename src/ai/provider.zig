//! AI Provider definitions and configuration.
//!
//! Defines the supported AI providers and their default configurations.

const std = @import("std");

/// Supported AI providers for command generation.
pub const Provider = enum {
    openai,
    anthropic,
    ollama,
    custom,

    /// Returns the default API endpoint for this provider.
    pub fn defaultEndpoint(self: Provider) ?[]const u8 {
        return switch (self) {
            .openai => "https://api.openai.com/v1/chat/completions",
            .anthropic => "https://api.anthropic.com/v1/messages",
            .ollama => "http://localhost:11434/api/generate",
            .custom => null,
        };
    }

    /// Returns the default model for this provider.
    pub fn defaultModel(self: Provider) ?[]const u8 {
        return switch (self) {
            .openai => "gpt-4o-mini",
            .anthropic => "claude-sonnet-4-20250514",
            .ollama => "codellama",
            .custom => null,
        };
    }

    /// Returns the environment variable name for the API key.
    pub fn apiKeyEnvVar(self: Provider) ?[]const u8 {
        return switch (self) {
            .openai => "OPENAI_API_KEY",
            .anthropic => "ANTHROPIC_API_KEY",
            .ollama => null, // Ollama doesn't require an API key
            .custom => "AI_API_KEY",
        };
    }

    /// Returns whether this provider requires an API key.
    pub fn requiresApiKey(self: Provider) bool {
        return self.apiKeyEnvVar() != null and self != .ollama;
    }
};

/// Configuration for an AI request.
pub const RequestConfig = struct {
    /// The provider to use.
    provider: Provider,
    /// API endpoint URL (uses provider default if null).
    endpoint: ?[]const u8 = null,
    /// Model name (uses provider default if null).
    model: ?[]const u8 = null,
    /// Custom system prompt prefix.
    system_prompt_prefix: ?[]const u8 = null,
    /// Maximum tokens in the response.
    max_tokens: u32 = 256,

    /// Gets the effective endpoint URL.
    pub fn getEndpoint(self: RequestConfig) ?[]const u8 {
        return self.endpoint orelse self.provider.defaultEndpoint();
    }

    /// Gets the effective model name.
    pub fn getModel(self: RequestConfig) ?[]const u8 {
        return self.model orelse self.provider.defaultModel();
    }
};

test "provider defaults" {
    const testing = std.testing;

    try testing.expectEqualStrings(
        "https://api.openai.com/v1/chat/completions",
        Provider.openai.defaultEndpoint().?,
    );
    try testing.expectEqualStrings("gpt-4o-mini", Provider.openai.defaultModel().?);
    try testing.expectEqualStrings("OPENAI_API_KEY", Provider.openai.apiKeyEnvVar().?);

    try testing.expectEqualStrings(
        "https://api.anthropic.com/v1/messages",
        Provider.anthropic.defaultEndpoint().?,
    );
    try testing.expectEqualStrings("claude-sonnet-4-20250514", Provider.anthropic.defaultModel().?);

    try testing.expect(Provider.ollama.apiKeyEnvVar() == null);
    try testing.expect(!Provider.ollama.requiresApiKey());
    try testing.expect(Provider.openai.requiresApiKey());
}
