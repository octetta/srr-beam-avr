defmodule SrrAvrTest do
  use ExUnit.Case

  alias SrrAvr.Client
  alias SRR.Wire

  @sim_path Path.expand("../../../build/avr_sim", __DIR__)
  @sim_compact_path Path.expand("../../../build/avr_sim_compact", __DIR__)
  @vectors_path Path.expand("vectors.json", __DIR__)

  test "CRC-16-CCITT canonical test vector" do
    assert Wire.crc16("123456789") == 0x29B1
  end

  test "COBS encode/decode round-trip with embedded zeros" do
    payload = <<0, 1, 2, 0, 0, 3, 255, 0>>
    encoded = Wire.cobs_encode(payload)
    assert :binary.match(encoded, <<0>>) == :nomatch
    assert {:ok, ^payload} = Wire.cobs_decode(encoded)
  end

  test "Wire frame encode/decode round-trip" do
    frame = Wire.encode_frame(:request, 1, 0x05, 42, <<0>>, session_id: 7)
    assert binary_part(frame, byte_size(frame) - 1, 1) == <<0>>
    packet = binary_part(frame, 0, byte_size(frame) - 1)

    assert {:ok,
            %{
              type: :request,
              service_id: 1,
              operation_id: 0x05,
              session_id: 7,
              trans_id: 42,
              payload: <<0>>
            }} = Wire.decode_frame(packet)
  end

  test "end-to-end Elixir Client <-> C avr_sim (GPIO, ADC, PWM, Pulse)" do
    assert File.exists?(@sim_path), "build/avr_sim missing — run `make sim` first"

    {:ok, avr} = Client.start_link(transport: {:sim, @sim_path})

    assert {:ok, "PONG"} = Client.ping(avr)

    assert :ok = Client.pin_mode(avr, 13, :output)
    assert :ok = Client.gpio_write(avr, 13, 1)
    assert {:ok, 1} = Client.gpio_read(avr, 13)

    # Fire-and-forget SRR_WIRE_PULSE sets pin 13 low without a reply frame
    assert :ok = Client.gpio_pulse(avr, 13, 0)
    assert {:ok, 0} = Client.gpio_read(avr, 13)

    # ADC channel 0..2 from avr_sim
    assert {:ok, 512} = Client.adc_read(avr, 0)
    assert {:ok, 256} = Client.adc_read(avr, 1)
    assert {:ok, 768} = Client.adc_read(avr, 2)

    # PWM analogWrite on pin 9
    assert :ok = Client.pwm_write(avr, 9, 192)
    assert {:ok, 1} = Client.gpio_read(avr, 9)

    # Invalid operation or serial pins 0/1 return AVR error frame
    assert {:error, {:avr_error, 0}} = Client.request(avr, 1, 0x7F, <<>>)
    assert {:error, {:avr_error, 0}} = Client.pin_mode(avr, 0, :output)
    assert {:error, {:avr_error, 0}} = Client.gpio_write(avr, 1, 1)

    assert :ok = Client.stop(avr)
  end

  test "Web UI HTTP endpoints and OTP supervision recovery" do
    {:ok, sup} =
      SrrAvr.Supervisor.start_link(
        client_name: :test_avr_client,
        web_name: :test_avr_web,
        transport: {:sim, @sim_path},
        port: 0
      )

    port = SrrAvr.Web.port(:test_avr_web)

    {200, html} = http_req(port, "GET", "/")
    assert html =~ "srr-beam-avr"
    assert html =~ ~s(href="/slides/")

    {200, slides_html} = http_req(port, "GET", "/slides/")
    assert slides_html =~ "Elixir Meets 2 KB of SRAM"

    {200, code_json} = http_req(port, "GET", "/api/code")
    code_resp = JSON.decode!(code_json)
    assert length(code_resp["files"]) == 9
    assert Enum.any?(code_resp["files"], &(&1["id"] == "ino" and &1["lines"] < 50))
    assert Enum.any?(code_resp["files"], &(&1["id"] == "tiny_c"))
    assert Enum.any?(code_resp["files"], &(&1["id"] == "wire_c"))

    {200, status_json} = http_req(port, "GET", "/api/status")
    status = JSON.decode!(status_json)
    assert status["pong"] == "PONG"
    assert status["adc"] == [512, 256, 768, 1023]
    old_pid = status["client"]["pid"]

    {200, gpio_json} = http_req(port, "POST", "/api/gpio?pin=13&val=1")
    gpio_resp = JSON.decode!(gpio_json)
    assert gpio_resp["val"] == 1
    assert gpio_resp["wire"]["tx"]["svc"] == 1
    assert gpio_resp["wire"]["tx"]["op"] == 3
    assert gpio_resp["wire"]["tx"]["bytes"] == 38
    assert gpio_resp["wire"]["rx"]["type"] == "reply"

    {200, prof_json} = http_req(port, "POST", "/api/profile?profile=compact")
    assert JSON.decode!(prof_json)["profile"] == "compact"

    {200, gpio_c_json} = http_req(port, "POST", "/api/gpio?pin=13&val=0")
    gpio_c_resp = JSON.decode!(gpio_c_json)
    assert gpio_c_resp["val"] == 0
    assert gpio_c_resp["wire"]["tx"]["bytes"] == 10
    assert gpio_c_resp["wire"]["rx"]["bytes"] == 10

    {200, prof_f_json} = http_req(port, "POST", "/api/profile?profile=full")
    assert JSON.decode!(prof_f_json)["profile"] == "full"

    {200, pwm_json} = http_req(port, "POST", "/api/pwm?pin=9&duty=128")
    assert JSON.decode!(pwm_json)["duty"] == 128

    {200, adc_set_json} = http_req(port, "POST", "/api/sim/adc?ch=0&raw=888")
    assert JSON.decode!(adc_set_json)["raw"] == 888

    {200, sim_status_json} = http_req(port, "GET", "/api/status")
    sim_status = JSON.decode!(sim_status_json)
    assert hd(sim_status["adc"]) == 888
    assert sim_status["sim"]["ep_bytes"] > 0
    assert sim_status["sim"]["rx_bytes"] > 0
    assert sim_status["sim"]["tx_bytes"] > 0
    assert sim_status["sim"]["rx_frames"] > 0
    assert sim_status["sim"]["pins"]["9"]["pwm"] == 128

    {200, _} = http_req(port, "POST", "/api/crash")
    Process.sleep(50)

    {200, recovered_json} = http_req(port, "GET", "/api/status")
    recovered = JSON.decode!(recovered_json)
    assert recovered["pong"] == "PONG"
    assert recovered["client"]["pid"] != old_pid

    Supervisor.stop(sup)
  end

  test "SidHook sends valid SRR_SVC_SID (0x0050) UDP datagrams" do
    {:ok, srv} = :gen_udp.open(0, [:binary, active: false])
    {:ok, port} = :inet.port(srv)

    task =
      Task.async(fn ->
        SrrAvr.SidHook.play(transport: {:udp, {127, 0, 0, 1}, port}, step_ms: 1, notes: [60, 64])
      end)

    frames = collect_udp_frames(srv, [])
    assert :ok = Task.await(task, 5_000)
    :gen_udp.close(srv)

    assert length(frames) >= 10
    assert Enum.all?(frames, &(&1.service_id == 0x0050))
    assert Enum.any?(frames, &(&1.operation_id == 0x0006))
    assert Enum.any?(frames, &(&1.operation_id == 0x0004))
  end

  test "Golden vectors from srr/tests/vectors.json match Wire.encode_frame & decode_frame" do
    vectors = @vectors_path |> File.read!() |> JSON.decode!()
    assert length(vectors) == 8

    msg_atom = %{2 => :request, 3 => :reply, 4 => :error, 5 => :pulse}

    for v <- vectors do
      profile = String.to_existing_atom(v["profile"])
      type = Map.fetch!(msg_atom, v["msg_type"])
      payload = Base.decode16!(v["payload_hex"], case: :mixed)
      expected_wire = Base.decode16!(v["wire_hex"], case: :mixed)

      encoded =
        Wire.encode_frame(type, v["service_id"], v["operation_id"], v["trans_id"], payload,
          profile: profile,
          flags: v["flags"],
          session_id: v["session_id"]
        )

      assert encoded == expected_wire, "encode mismatch for #{v["name"]}"
      assert byte_size(encoded) == v["wire_bytes"]

      packet = binary_part(encoded, 0, byte_size(encoded) - 1)
      {:ok, decoded} = Wire.decode_frame(packet)
      assert decoded.profile == profile
      assert decoded.type == type
      assert decoded.service_id == v["service_id"]
      assert decoded.operation_id == v["operation_id"]
      assert decoded.flags == v["flags"]
      assert decoded.payload == payload
    end
  end

  test "Compact profile works against dual avr_sim and compact-only avr_sim_compact (with 8-bit tid wrap)" do
    for sim_bin <- [@sim_path, @sim_compact_path] do
      assert File.exists?(sim_bin), "#{sim_bin} missing"
      {:ok, avr} = Client.start_link(transport: {:sim, sim_bin}, profile: :compact)

      assert {:ok, "PONG"} = Client.ping(avr)
      assert :ok = Client.pin_mode(avr, 13, :output)
      assert :ok = Client.gpio_write(avr, 13, 1)
      assert {:ok, 1} = Client.gpio_read(avr, 13)
      assert :ok = Client.gpio_pulse(avr, 13, 0)
      assert {:ok, 0} = Client.gpio_read(avr, 13)
      assert {:ok, 512} = Client.adc_read(avr, 0)
      assert :ok = Client.pwm_write(avr, 9, 128)
      assert {:error, {:avr_error, 0}} = Client.request(avr, 1, 0x7F, <<>>)

      # Wrap past 255 in 8-bit compact trans_id
      for _ <- 1..260 do
        assert {:ok, "PONG"} = Client.ping(avr)
      end

      assert :ok = Client.stop(avr)
    end
  end

  defp collect_udp_frames(srv, acc) do
    case :gen_udp.recv(srv, 0, 200) do
      {:ok, {_ip, _port, bin}} ->
        {:ok, frame} = Wire.decode_udp_datagram(bin)
        collect_udp_frames(srv, [frame | acc])

      {:error, :timeout} ->
        Enum.reverse(acc)
    end
  end

  defp http_req(port, method, path) do
    {:ok, sock} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    :ok = :gen_tcp.send(sock, "#{method} #{path} HTTP/1.1\r\nHost: localhost\r\n\r\n")
    raw = recv_all(sock, <<>>)
    :gen_tcp.close(sock)

    [head, body] = String.split(raw, "\r\n\r\n", parts: 2)
    [status_line | _] = String.split(head, "\r\n")
    [_http, code_str | _] = String.split(status_line, " ")
    {String.to_integer(code_str), body}
  end

  defp recv_all(sock, acc) do
    case :gen_tcp.recv(sock, 0, 2_000) do
      {:ok, chunk} -> recv_all(sock, acc <> chunk)
      {:error, :closed} -> acc
    end
  end
end
