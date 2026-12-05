defmodule SrrAvr.SidHook do
  @moduledoc """
  30-second ElixirConf.eu opener: drives a Parallax P1 (SIDcog) or `lux/build/sid_emu`
  over SRR Wire v1 to play a C64-style SID arpeggio and chord before diving into AVR.
  """

  alias SRR.Wire

  @svc_sid 0x0050
  @op_write_reg 0x0001
  @op_reset 0x0004
  @op_note_on 0x0006
  @op_note_off 0x0007

  @doc "Resolves SID transport from `SID_SERIAL` (P1 UART) or `SID_HOST`/`SID_PORT` (default 127.0.0.1:5555)."
  def default_transport do
    case System.get_env("SID_SERIAL") do
      nil -> udp_from_env()
      "" -> udp_from_env()
      dev -> {:serial, dev, String.to_integer(System.get_env("SID_BAUD", "115200"))}
    end
  end

  defp udp_from_env do
    host =
      System.get_env("SID_HOST", "127.0.0.1")
      |> String.to_charlist()
      |> :inet.parse_address()
      |> case do
        {:ok, ip} -> ip
        _ -> {127, 0, 0, 1}
      end

    port = String.to_integer(System.get_env("SID_PORT", "5555"))
    {:udp, host, port}
  end

  @doc """
  Plays a quick 3-voice SID arpeggio + C-major chord (~2.5 seconds).
  """
  def play(opts \\ []) do
    transport = Keyword.get(opts, :transport, default_transport())
    step_ms = Keyword.get(opts, :step_ms, 95)
    arpeggio = Keyword.get(opts, :notes, [48, 55, 60, 64, 67, 72, 67, 64, 60, 55, 48])

    with {:ok, conn} <- open(transport) do
      try do
        # Reset chip 0, set 50% pulse width on voices 0..2, and max volume (0x0F)
        send_op(conn, @op_reset, <<>>, 1)
        send_op(conn, @op_write_reg, <<0x03, 0x08>>, 2)
        send_op(conn, @op_write_reg, <<0x0A, 0x08>>, 3)
        send_op(conn, @op_write_reg, <<0x11, 0x08>>, 4)
        send_op(conn, @op_write_reg, <<0x18, 0x0F>>, 5)

        # Classic C64 fast pulse arpeggio on voice 0
        {tid, _} =
          Enum.reduce(arpeggio, {10, 0}, fn note, {tid, _} ->
            send_op(conn, @op_note_on, <<0, note, 0x40, 0x08, 0xA0>>, tid)
            Process.sleep(step_ms)
            {tid + 1, note}
          end)

        # 3-voice C major chord (C3 + E4 + G4)
        send_op(conn, @op_note_on, <<0, 48, 0x20, 0x09, 0xA0>>, tid)
        send_op(conn, @op_note_on, <<1, 64, 0x40, 0x09, 0x90>>, tid + 1)
        send_op(conn, @op_note_on, <<2, 67, 0x40, 0x09, 0x90>>, tid + 2)
        Process.sleep(step_ms * 7)

        for v <- 0..2 do
          send_op(conn, @op_note_off, <<v>>, tid + 3 + v)
        end

        Process.sleep(150)
        send_op(conn, @op_reset, <<>>, tid + 10)
        :ok
      after
        close(conn)
      end
    end
  end

  defp open({:udp, host, port}) do
    case :gen_udp.open(0, [:binary, active: false]) do
      {:ok, sock} -> {:ok, {:udp, sock, host, port}}
      err -> err
    end
  end

  defp open({:serial, device, baud}) do
    case System.find_executable("socat") do
      nil ->
        {:error, :socat_not_found}

      socat ->
        args = ["STDIO", "FILE:#{device},b#{baud},raw,echo=0"]

        port =
          Port.open({:spawn_executable, socat}, [:binary, :exit_status, :use_stdio, args: args])

        {:ok, {:serial, port}}
    end
  end

  defp send_op({:udp, sock, host, port}, op_id, payload, tid) do
    dgram = Wire.encode_udp_datagram(:request, @svc_sid, op_id, tid, payload)
    :gen_udp.send(sock, host, port, dgram)
    # Drain reply if available without blocking if headless/fire-and-forget
    _ = :gen_udp.recv(sock, 0, 50)
    :ok
  end

  defp send_op({:serial, port}, op_id, payload, tid) do
    frame = Wire.encode_frame(:request, @svc_sid, op_id, tid, payload)
    Port.command(port, frame)
    :ok
  end

  defp close({:udp, sock, _host, _port}), do: :gen_udp.close(sock)
  defp close({:serial, port}), do: if(Port.info(port) != nil, do: Port.close(port))
end
