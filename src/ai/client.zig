//! AI HTTP Client for command generation.
//!
//! Handles building HTTP requests and parsing responses for different
//! AI providers (OpenAI, Anthropic, Ollama).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Provider = @import("provider.zig").Provider;
const RequestConfig = @import("provider.zig").RequestConfig;
const Credentials = @import("credentials.zig").Credentials;

const log = std.log.scoped(.ai_client);

/// AI client for making API requests.
pub const Client = struct {
    allocator: Allocator,
    config: RequestConfig,
    credentials: Credentials,

    pub const Error = error{
        NoProvider,
        NoEndpoint,
        NoModel,
        NoApiKey,
        RequestFailed,
        InvalidResponse,
        OutOfMemory,
    } || std.http.Client.Request.Error || std.Uri.ParseError;

    /// Creates a new AI client with the given configuration.
    pub fn init(allocator: Allocator, config: RequestConfig) Client {
        return .{
            .allocator = allocator,
            .config = config,
            .credentials = Credentials.loadFromEnv(config.provider),
        };
    }

    /// Generates a shell command from a natural language prompt.
    /// Returns the generated command string, which must be freed by the caller.
    pub fn generateCommand(
        self: *Client,
        prompt: []const u8,
        shell: []const u8,
        os_name: []const u8,
    ) Error![]const u8 {
        const endpoint = self.config.getEndpoint() orelse return error.NoEndpoint;
        const model = self.config.getModel() orelse return error.NoModel;

        // Check credentials
        if (self.config.provider.requiresApiKey() and !self.credentials.isValid(self.config.provider)) {
            return error.NoApiKey;
        }

        // Build the request body
        const body = try self.buildRequestBody(prompt, model, shell, os_name);
        defer self.allocator.free(body);

        // Make the HTTP request
        const response = try self.makeRequest(endpoint, body);
        defer self.allocator.free(response);

        // Parse the response
        return try self.parseResponse(response);
    }

    /// Builds the request body JSON based on the provider.
    fn buildRequestBody(
        self: *Client,
        prompt: []const u8,
        model: []const u8,
        shell: []const u8,
        os_name: []const u8,
    ) Error![]const u8 {
        const system_prompt = try self.buildSystemPrompt(shell, os_name);
        defer self.allocator.free(system_prompt);

        return switch (self.config.provider) {
            .openai, .custom => try self.buildOpenAIBody(prompt, model, system_prompt),
            .anthropic => try self.buildAnthropicBody(prompt, model, system_prompt),
            .ollama => try self.buildOllamaBody(prompt, model, system_prompt),
        };
    }

    /// Builds the system prompt for command generation.
    fn buildSystemPrompt(self: *Client, shell: []const u8, os_name: []const u8) Error![]const u8 {
        const base_prompt =
            \\You are a shell command generator. Output ONLY the command, no explanation.
            \\Rules:
            \\- Prefer portable POSIX commands when possible
            \\- Include safety flags for destructive operations (-i for rm, etc.)
            \\- Never output dangerous commands (rm -rf /, fork bombs, etc.)
            \\- Output only the command, nothing else
        ;

        const context = try std.fmt.allocPrint(
            self.allocator,
            "\nCurrent shell: {s}, OS: {s}",
            .{ shell, os_name },
        );
        defer self.allocator.free(context);

        if (self.config.system_prompt_prefix) |prefix| {
            return try std.fmt.allocPrint(
                self.allocator,
                "{s}\n{s}{s}",
                .{ prefix, base_prompt, context },
            );
        }

        return try std.fmt.allocPrint(
            self.allocator,
            "{s}{s}",
            .{ base_prompt, context },
        );
    }

    /// Builds an OpenAI-compatible request body.
    fn buildOpenAIBody(
        self: *Client,
        prompt: []const u8,
        model: []const u8,
        system_prompt: []const u8,
    ) Error![]const u8 {
        // Escape JSON strings
        const escaped_system = try jsonEscape(self.allocator, system_prompt);
        defer self.allocator.free(escaped_system);
        const escaped_prompt = try jsonEscape(self.allocator, prompt);
        defer self.allocator.free(escaped_prompt);

        return try std.fmt.allocPrint(
            self.allocator,
            \\{{"model":"{s}","max_tokens":{d},"messages":[{{"role":"system","content":"{s}"}},{{"role":"user","content":"{s}"}}]}}
        ,
            .{ model, self.config.max_tokens, escaped_system, escaped_prompt },
        );
    }

    /// Builds an Anthropic-compatible request body.
    fn buildAnthropicBody(
        self: *Client,
        prompt: []const u8,
        model: []const u8,
        system_prompt: []const u8,
    ) Error![]const u8 {
        const escaped_system = try jsonEscape(self.allocator, system_prompt);
        defer self.allocator.free(escaped_system);
        const escaped_prompt = try jsonEscape(self.allocator, prompt);
        defer self.allocator.free(escaped_prompt);

        return try std.fmt.allocPrint(
            self.allocator,
            \\{{"model":"{s}","max_tokens":{d},"system":"{s}","messages":[{{"role":"user","content":"{s}"}}]}}
        ,
            .{ model, self.config.max_tokens, escaped_system, escaped_prompt },
        );
    }

    /// Builds an Ollama-compatible request body.
    fn buildOllamaBody(
        self: *Client,
        prompt: []const u8,
        model: []const u8,
        system_prompt: []const u8,
    ) Error![]const u8 {
        const escaped_system = try jsonEscape(self.allocator, system_prompt);
        defer self.allocator.free(escaped_system);
        const escaped_prompt = try jsonEscape(self.allocator, prompt);
        defer self.allocator.free(escaped_prompt);

        return try std.fmt.allocPrint(
            self.allocator,
            \\{{"model":"{s}","system":"{s}","prompt":"{s}","stream":false}}
        ,
            .{ model, escaped_system, escaped_prompt },
        );
    }

    /// Makes an HTTP request to the AI provider.
    fn makeRequest(self: *Client, endpoint: []const u8, body: []const u8) Error![]const u8 {
        var http_client = std.http.Client{ .allocator = self.allocator };
        defer http_client.deinit();

        const uri = try std.Uri.parse(endpoint);

        var server_header_buffer: [16 * 1024]u8 = undefined;
        var req = try http_client.open(.POST, uri, .{
            .server_header_buffer = &server_header_buffer,
        });
        defer req.deinit();

        // Set headers
        req.headers.content_type = .{ .override = "application/json" };

        // Add authorization header based on provider
        if (self.credentials.getApiKey()) |api_key| {
            switch (self.config.provider) {
                .openai, .custom => {
                    const auth_header = try std.fmt.allocPrint(
                        self.allocator,
                        "Bearer {s}",
                        .{api_key},
                    );
                    defer self.allocator.free(auth_header);
                    req.headers.authorization = .{ .override = auth_header };
                },
                .anthropic => {
                    req.extra_headers = &.{
                        .{ .name = "x-api-key", .value = api_key },
                        .{ .name = "anthropic-version", .value = "2023-06-01" },
                    };
                },
                .ollama => {},
            }
        }

        req.transfer_encoding = .{ .content_length = body.len };

        try req.send();
        try req.writeAll(body);
        try req.finish();
        try req.wait();

        if (req.status != .ok) {
            log.err("AI request failed with status: {}", .{req.status});
            return error.RequestFailed;
        }

        // Read response body
        var response_body = std.ArrayList(u8).init(self.allocator);
        errdefer response_body.deinit();

        var buf: [4096]u8 = undefined;
        while (true) {
            const n = try req.reader().read(&buf);
            if (n == 0) break;
            try response_body.appendSlice(buf[0..n]);
        }

        return response_body.toOwnedSlice();
    }

    /// Parses the response JSON and extracts the generated command.
    fn parseResponse(self: *Client, response: []const u8) Error![]const u8 {
        return switch (self.config.provider) {
            .openai, .custom => try self.parseOpenAIResponse(response),
            .anthropic => try self.parseAnthropicResponse(response),
            .ollama => try self.parseOllamaResponse(response),
        };
    }

    /// Parses an OpenAI-format response.
    fn parseOpenAIResponse(self: *Client, response: []const u8) Error![]const u8 {
        // Look for "content":" pattern and extract the value
        const content_key = "\"content\":\"";
        const start = std.mem.indexOf(u8, response, content_key) orelse return error.InvalidResponse;
        const content_start = start + content_key.len;
        const content_end = std.mem.indexOfPos(u8, response, content_start, "\"") orelse return error.InvalidResponse;

        const content = response[content_start..content_end];
        return try jsonUnescape(self.allocator, content);
    }

    /// Parses an Anthropic-format response.
    fn parseAnthropicResponse(self: *Client, response: []const u8) Error![]const u8 {
        // Anthropic returns: {"content":[{"type":"text","text":"..."}],...}
        const text_key = "\"text\":\"";
        const start = std.mem.indexOf(u8, response, text_key) orelse return error.InvalidResponse;
        const text_start = start + text_key.len;
        const text_end = std.mem.indexOfPos(u8, response, text_start, "\"") orelse return error.InvalidResponse;

        const text = response[text_start..text_end];
        return try jsonUnescape(self.allocator, text);
    }

    /// Parses an Ollama-format response.
    fn parseOllamaResponse(self: *Client, response: []const u8) Error![]const u8 {
        // Ollama returns: {"response":"...","done":true,...}
        const response_key = "\"response\":\"";
        const start = std.mem.indexOf(u8, response, response_key) orelse return error.InvalidResponse;
        const response_start = start + response_key.len;
        const response_end = std.mem.indexOfPos(u8, response, response_start, "\"") orelse return error.InvalidResponse;

        const text = response[response_start..response_end];
        return try jsonUnescape(self.allocator, text);
    }
};

/// Escapes a string for use in JSON.
fn jsonEscape(allocator: Allocator, input: []const u8) Allocator.Error![]const u8 {
    var result = std.ArrayList(u8).init(allocator);
    errdefer result.deinit();

    for (input) |c| {
        switch (c) {
            '"' => try result.appendSlice("\\\""),
            '\\' => try result.appendSlice("\\\\"),
            '\n' => try result.appendSlice("\\n"),
            '\r' => try result.appendSlice("\\r"),
            '\t' => try result.appendSlice("\\t"),
            else => try result.append(c),
        }
    }

    return result.toOwnedSlice();
}

/// Unescapes a JSON string.
fn jsonUnescape(allocator: Allocator, input: []const u8) Allocator.Error![]const u8 {
    var result = std.ArrayList(u8).init(allocator);
    errdefer result.deinit();

    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '\\' and i + 1 < input.len) {
            switch (input[i + 1]) {
                '"' => {
                    try result.append('"');
                    i += 2;
                },
                '\\' => {
                    try result.append('\\');
                    i += 2;
                },
                'n' => {
                    try result.append('\n');
                    i += 2;
                },
                'r' => {
                    try result.append('\r');
                    i += 2;
                },
                't' => {
                    try result.append('\t');
                    i += 2;
                },
                else => {
                    try result.append(input[i]);
                    i += 1;
                },
            }
        } else {
            try result.append(input[i]);
            i += 1;
        }
    }

    return result.toOwnedSlice();
}

test "json escape" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const escaped = try jsonEscape(allocator, "hello\nworld\"test");
    defer allocator.free(escaped);
    try testing.expectEqualStrings("hello\\nworld\\\"test", escaped);
}

test "json unescape" {
    const testing = std.testing;
    const allocator = testing.allocator;

    const unescaped = try jsonUnescape(allocator, "hello\\nworld\\\"test");
    defer allocator.free(unescaped);
    try testing.expectEqualStrings("hello\nworld\"test", unescaped);
}

test "build system prompt" {
    const testing = std.testing;
    const allocator = testing.allocator;

    var client = Client.init(allocator, .{ .provider = .openai });
    const prompt = try client.buildSystemPrompt("zsh", "macOS");
    defer allocator.free(prompt);

    try testing.expect(std.mem.indexOf(u8, prompt, "shell command generator") != null);
    try testing.expect(std.mem.indexOf(u8, prompt, "zsh") != null);
    try testing.expect(std.mem.indexOf(u8, prompt, "macOS") != null);
}
