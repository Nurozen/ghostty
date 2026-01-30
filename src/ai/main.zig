//! AI Module for command generation.
//!
//! This module provides AI-powered shell command generation from
//! natural language descriptions. It supports multiple AI providers
//! (OpenAI, Anthropic, Ollama, and custom endpoints).

const std = @import("std");

pub const provider = @import("provider.zig");
pub const client = @import("client.zig");
pub const credentials = @import("credentials.zig");

pub const Provider = provider.Provider;
pub const Client = client.Client;
pub const Credentials = credentials.Credentials;

test {
    std.testing.refAllDecls(@This());
}
