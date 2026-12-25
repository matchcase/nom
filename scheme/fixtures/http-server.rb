#!/usr/bin/env ruby

require "json"
require "socket"

capture = ARGV.fetch(0)
parent = Process.ppid
Thread.new do
  loop do
    sleep 0.1
    exit! 1 if Process.ppid != parent
  end
end

server = TCPServer.new("127.0.0.1", 0)
port_path = File.join(capture, "port")
port_pending = "#{port_path}.pending"
File.write(port_pending, server.addr[1].to_s)
File.rename(port_pending, port_path)

def response(socket, status, body, extra_headers = {})
  reason = status == 200 ? "OK" : "Error"
  socket.write("HTTP/1.1 #{status} #{reason}\r\n")
  socket.write("Content-Type: application/json\r\n")
  socket.write("Content-Length: #{body.bytesize}\r\n")
  extra_headers.each { |name, value| socket.write("#{name}: #{value}\r\n") }
  socket.write("Connection: close\r\n\r\n")
  socket.write(body)
end

def answer_payload(text)
  {
    choices: [
      {
        message: {
          tool_calls: [
            {
              id: "call-answer",
              type: "function",
              function: {
                name: "nom_answer",
                arguments: JSON.generate(text: text)
              }
            }
          ]
        }
      }
    ],
    usage: { prompt_tokens: 10, completion_tokens: 5 }
  }
end

flaky_seen = 0
rate_limited_seen = 0
deterministic_seen = 0
overbound_seen = 0
correctable_seen = 0
reasoning_seen = 0
overloaded_seen = 0
unimplemented_seen = 0

# Serve until the suite says stop. This used to be a fixed connection count,
# which meant any change to how many requests a scenario makes silently starved
# a later test of a server rather than failing it for its own reason -- and
# corrective turns changed exactly that, since a refused response is now
# re-asked. The suite ends by requesting /shutdown.
loop do
  socket = server.accept
  begin
    request_line = socket.gets&.strip
    raise "missing request line" unless request_line

    headers = {}
    while (line = socket.gets)
      line = line.chomp
      break if line.empty?

      name, value = line.split(":", 2)
      headers[name.downcase] = value.to_s.strip
    end
    body = socket.read(headers.fetch("content-length", "0").to_i)
    path = request_line.split.fetch(1)

    case path
    when "/answer"
      File.binwrite(File.join(capture, "request.json"), body)
      File.write(
        File.join(capture, "authorization"),
        headers.fetch("authorization", "")
      )
      payload = {
        choices: [
          {
            message: {
              tool_calls: [
                {
                  id: "call-answer",
                  type: "function",
                  function: {
                    name: "nom_answer",
                    arguments: JSON.generate(text: "HTTP adapter completed.")
                  }
                }
              ]
            }
          }
        ],
        usage: {
          prompt_tokens: 10,
          completion_tokens: 5,
          prompt_tokens_details: { cached_tokens: 2 },
          prompt_cache_hit_tokens: 2,
          prompt_cache_miss_tokens: 8,
          # This foreign Anthropic extension must not be interpreted as an
          # OpenAI Chat cache-write charge.
          cache_creation_input_tokens: 3
        }
      }
      response(socket, 200, JSON.generate(payload))
    when "/large"
      response(socket, 200, JSON.generate(data: "x" * 4096))
    when "/oversized-answer"
      payload = {
        choices: [
          {
            message: {
              tool_calls: [
                {
                  id: "call-oversized-answer",
                  type: "function",
                  function: {
                    name: "nom_answer",
                    arguments: JSON.generate(text: "é" * 1600)
                  }
                }
              ]
            }
          }
        ]
      }
      response(socket, 200, JSON.generate(payload))
    when "/invalid-write"
      payload = {
        choices: [
          {
            message: {
              tool_calls: [
                {
                  id: "call-invalid-write",
                  type: "function",
                  function: {
                    name: "write_file",
                    arguments: JSON.generate(
                      path: "result.txt",
                      content: "UNPUBLISHED-WRITE-CONTENT-62f1",
                      expected: "absent",
                      max_bytes: 1
                    )
                  }
                }
              ]
            }
          }
        ]
      }
      response(socket, 200, JSON.generate(payload))
    when "/flaky"
      # Transient refusals, then an ordinary answer. This is what a live
      # endpoint does under load, and it used to be terminal for the work cell.
      flaky_seen += 1
      File.write(File.join(capture, "flaky-count"), flaky_seen.to_s)
      if flaky_seen < 3
        response(socket, 503, JSON.generate(error: "overloaded"))
      else
        response(socket, 200, JSON.generate(answer_payload("Recovered after 503.")))
      end
    when "/rate-limited"
      # 429 WITH the header that says when to come back. An endpoint that
      # publishes its rate-limit window is the case nom's own backoff must
      # yield to: guessing 8s against a 30s window keeps arriving early.
      # One second here, because the suite has to wait it out.
      rate_limited_seen += 1
      File.write(File.join(capture, "rate-limited-count"),
                 rate_limited_seen.to_s)
      if rate_limited_seen < 2
        response(socket, 429, JSON.generate(error: "slow down"),
                 { "Retry-After" => "1" })
      else
        response(socket, 200,
                 JSON.generate(answer_payload("Recovered after 429.")))
      end
    when "/overloaded"
      # 529 is not in anyone's standard list, and is exactly how an
      # Anthropic-compatible endpoint says "overloaded". A retry policy that
      # enumerates 500/502/503/504 gives up on the one status most likely to
      # clear on its own.
      overloaded_seen += 1
      File.write(File.join(capture, "overloaded-count"), overloaded_seen.to_s)
      if overloaded_seen < 2
        response(socket, 529, JSON.generate(error: "overloaded"))
      else
        response(socket, 200, JSON.generate(answer_payload("Recovered after 529.")))
      end
    when "/unimplemented"
      # A 5xx that is still the server refusing outright. Asking again cannot
      # change it, so the range must not swallow it.
      unimplemented_seen += 1
      File.write(
        File.join(capture, "unimplemented-count"), unimplemented_seen.to_s
      )
      response(socket, 501, JSON.generate(error: "not implemented"))
    when "/reasoning"
      reasoning_seen += 1
      if reasoning_seen > 1
        # Capture the follow-up request: what nom sends back AFTER a
        # thinking-mode tool-call turn is exactly what native replay must
        # get right.
        File.binwrite(
          File.join(capture, "request-reasoning-followup.json"), body)
        response(
          socket, 200,
          JSON.generate(answer_payload("Answered after reasoning."))
        )
        socket.close
        next
      end
      # What a reasoning model actually returns. Everything here except role,
      # content and tool_calls is transport: re-sending it on every later turn
      # is what made a live 78 KB request 53% envelope.
      payload = {
        id: "chatcmpl-reasoning",
        object: "chat.completion",
        created: 1_785_500_226,
        model: "test-reasoner",
        system_fingerprint: "fp_UNPUBLISHED_FINGERPRINT_9f2c",
        choices: [
          {
            index: 0,
            finish_reason: "tool_calls",
            logprobs: nil,
            message: {
              role: "assistant",
              content: "Answering now.",
              reasoning_content: "UNPUBLISHED-REASONING-TRACE-4b7e " * 40,
              # An ordinary tool call, which is the path that carried the
              # whole response body into context. `nom_answer` and the other
              # control responses always published their own text and were
              # never affected. read_file is auto-approved under the default
              # policy, so the turn completes and the next response answers.
              tool_calls: [
                {
                  id: "call-reasoned-write",
                  type: "function",
                  function: {
                    name: "read_file",
                    arguments: JSON.generate(path: "result.txt", max_bytes: 64)
                  }
                }
              ]
            }
          }
        ],
        usage: { prompt_tokens: 10, completion_tokens: 5 }
      }
      response(socket, 200, JSON.generate(payload))
    when "/overbound"
      # A 200 whose body is over the client's configured response bound. The
      # POST completed and was billed; the body will be the same size on every
      # re-ask, so a retry policy that classifies the overflow as transient
      # buys the identical failure max-attempts times.
      overbound_seen += 1
      File.write(File.join(capture, "overbound-count"), overbound_seen.to_s)
      padding = "UNPUBLISHED-OVERBOUND-PADDING-8c3a " * 64
      response(
        socket, 200,
        JSON.generate(answer_payload("Too big to carry. " + padding))
      )
    when "/deterministic"
      # A 400 is the endpoint saying the request is wrong. Asking again only
      # spends time, so this must be requested exactly once.
      deterministic_seen += 1
      File.write(
        File.join(capture, "deterministic-count"), deterministic_seen.to_s
      )
      response(socket, 400, JSON.generate(error: "bad request"))
    when "/correctable"
      # A response the adapter cannot turn into a protocol value, then an
      # ordinary answer. This is the model mistake a live model actually makes,
      # and the work cell has to survive the first one to reach the second.
      correctable_seen += 1
      File.write(
        File.join(capture, "correctable-count"), correctable_seen.to_s
      )
      File.binwrite(
        File.join(capture, "correctable-request-#{correctable_seen}.json"), body
      )
      if correctable_seen == 1
        payload = {
          choices: [
            {
              message: {
                tool_calls: [
                  {
                    id: "call-bad-arguments",
                    type: "function",
                    function: {
                      name: "nom_answer",
                      arguments: JSON.generate(not_the_required_field: "x")
                    }
                  }
                ]
              }
            }
          ]
        }
        response(socket, 200, JSON.generate(payload))
      else
        response(
          socket, 200,
          JSON.generate(answer_payload("Recovered after a rejected response."))
        )
      end
    when "/shutdown"
      response(socket, 200, JSON.generate(ok: true))
      socket.close
      break
    when "/slow"
      File.write(File.join(capture, "slow-seen"), "1")
      sleep 2
      response(socket, 200, JSON.generate(ok: true))
    else
      response(socket, 404, JSON.generate(error: "unknown path"))
    end
  rescue Errno::EPIPE, Errno::ECONNRESET
    # A cancelled client is the expected /slow result.
  ensure
    socket.close
  end
end

server.close
