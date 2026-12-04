defmodule SrrAvr.Wire do
  @moduledoc """
  Pure-Elixir implementation of SRR Wire v1 framing:
  32-byte little-endian header + payload + CRC-16-CCITT + COBS + 0x00 delimiter.
  """

  import Bitwise

  @magic 0x53525231
  @version 1
  @header_size 32

  @msg_types %{
    hello: 1,
    request: 2,
    reply: 3,
    error: 4,
    pulse: 5,
    cancel: 6,
    goodbye: 7
  }

  @msg_names Map.new(@msg_types, fn {k, v} -> {v, k} end)

  @doc "CRC-16-CCITT (False): poly 0x1021, init 0xFFFF, no reflect."
  @spec crc16(binary(), non_neg_integer()) :: non_neg_integer()
  def crc16(data, init_crc \\ 0xFFFF) when is_binary(data) do
    do_crc16(data, init_crc &&& 0xFFFF)
  end

  defp do_crc16(<<>>, crc), do: crc

  defp do_crc16(<<byte, rest::binary>>, crc) do
    crc = bxor(crc, byte <<< 8) &&& 0xFFFF

    crc =
      Enum.reduce(0..7, crc, fn _, acc ->
        if (acc &&& 0x8000) != 0 do
          bxor(acc <<< 1, 0x1021) &&& 0xFFFF
        else
          (acc <<< 1) &&& 0xFFFF
        end
      end)

    do_crc16(rest, crc)
  end

  @doc "Consistent Overhead Byte Stuffing (COBS) encode (without trailing 0x00 delimiter)."
  @spec cobs_encode(binary()) :: binary()
  def cobs_encode(src) when is_binary(src) do
    cobs_enc_loop(src, [], 1, [])
  end

  defp cobs_enc_loop(<<>>, acc_blocks, code, current) do
    block = [code | Enum.reverse(current)]
    IO.iodata_to_binary(Enum.reverse([block | acc_blocks]))
  end

  defp cobs_enc_loop(<<0, rest::binary>>, acc_blocks, code, current) do
    block = [code | Enum.reverse(current)]
    cobs_enc_loop(rest, [block | acc_blocks], 1, [])
  end

  defp cobs_enc_loop(<<byte, rest::binary>>, acc_blocks, 255, current) do
    block = [255 | Enum.reverse(current)]
    cobs_enc_loop(rest, [block | acc_blocks], 2, [byte])
  end

  defp cobs_enc_loop(<<byte, rest::binary>>, acc_blocks, code, current) do
    cobs_enc_loop(rest, acc_blocks, code + 1, [byte | current])
  end

  @doc "Consistent Overhead Byte Stuffing (COBS) decode (without trailing 0x00 delimiter)."
  @spec cobs_decode(binary()) :: {:ok, binary()} | {:error, :malformed_cobs}
  def cobs_decode(<<>>), do: {:error, :malformed_cobs}
  def cobs_decode(src) when is_binary(src), do: cobs_dec_loop(src, [])

  defp cobs_dec_loop(<<>>, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp cobs_dec_loop(<<0, _::binary>>, _acc), do: {:error, :malformed_cobs}

  defp cobs_dec_loop(<<code, rest::binary>>, acc) do
    data_len = code - 1

    if byte_size(rest) < data_len do
      {:error, :malformed_cobs}
    else
      <<chunk::binary-size(^data_len), tail::binary>> = rest

      if :binary.match(chunk, <<0>>) != :nomatch do
        {:error, :malformed_cobs}
      else
        acc =
          if code < 255 and tail != <<>> do
            [<<0>>, chunk | acc]
          else
            [chunk | acc]
          end

        cobs_dec_loop(tail, acc)
      end
    end
  end

  @doc "Encodes the 32-byte little-endian SRR Wire v1 header."
  @spec encode_header(atom(), non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer(), keyword()) ::
          binary()
  def encode_header(msg_type, service_id, operation_id, trans_id, payload_len, opts \\ []) do
    type_code = Map.fetch!(@msg_types, msg_type)
    flags = Keyword.get(opts, :flags, 0)
    session_id = Keyword.get(opts, :session_id, 1)

    <<@magic::32-little, @version::16-little, type_code::16-little, flags::16-little,
      service_id::16-little, operation_id::16-little, 0::16-little, session_id::32-little,
      trans_id::64-little, payload_len::32-little>>
  end

  @doc "Encodes a raw UDP datagram (32B header + payload, no COBS/CRC)."
  @spec encode_udp_datagram(atom(), non_neg_integer(), non_neg_integer(), non_neg_integer(), binary(), keyword()) ::
          binary()
  def encode_udp_datagram(msg_type, service_id, operation_id, trans_id, payload \\ <<>>, opts \\ [])
      when is_binary(payload) do
    encode_header(msg_type, service_id, operation_id, trans_id, byte_size(payload), opts) <> payload
  end

  @doc "Decodes a raw UDP datagram (32B header + payload)."
  @spec decode_udp_datagram(binary()) :: {:ok, map()} | {:error, term()}
  def decode_udp_datagram(<<@magic::32-little, @version::16-little, type_code::16-little, flags::16-little,
                            service_id::16-little, operation_id::16-little, _reserved::16-little,
                            session_id::32-little, trans_id::64-little, payload_len::32-little,
                            payload::binary>>) do
    if byte_size(payload) >= payload_len do
      <<data::binary-size(^payload_len), _rest::binary>> = payload

      {:ok,
       %{
         type: Map.get(@msg_names, type_code, {:unknown, type_code}),
         flags: flags,
         service_id: service_id,
         operation_id: operation_id,
         session_id: session_id,
         trans_id: trans_id,
         payload: data
       }}
    else
      {:error, :length_mismatch}
    end
  end

  def decode_udp_datagram(_), do: {:error, :bad_header}

  @doc "Encodes a complete COBS-framed SRR Wire v1 packet (`profile: :full | :compact`) with trailing 0x00 delimiter."
  @spec encode_frame(atom(), non_neg_integer(), non_neg_integer(), non_neg_integer(), binary(), keyword()) ::
          binary()
  def encode_frame(msg_type, service_id, operation_id, trans_id, payload \\ <<>>, opts \\ [])
      when is_binary(payload) do
    body =
      case Keyword.get(opts, :profile, :full) do
        :full ->
          encode_udp_datagram(msg_type, service_id, operation_id, trans_id, payload, opts)

        :compact ->
          encode_compact_body(msg_type, service_id, operation_id, trans_id, payload, opts)
      end

    crc = crc16(body)
    raw = body <> <<crc::16-little>>
    cobs_encode(raw) <> <<0>>
  end

  defp encode_compact_body(msg_type, service_id, operation_id, trans_id, payload, opts) do
    if service_id not in 0..255 or operation_id not in 0..255 do
      raise ArgumentError, "compact profile requires service_id and operation_id in 0..255"
    end

    type_code = Map.fetch!(@msg_types, msg_type)
    flags = Keyword.get(opts, :flags, 0)

    compact_payload =
      if msg_type == :error and payload == <<>> do
        <<flags &&& 0xFF::8>>
      else
        payload
      end

    <<0xA::4, type_code::4, service_id::8, operation_id::8, trans_id &&& 0xFF::8,
      compact_payload::binary>>
  end

  @doc "Decodes one COBS packet (without the trailing 0x00 delimiter), auto-detecting :full vs :compact."
  @spec decode_frame(binary()) :: {:ok, map()} | {:error, term()}
  def decode_frame(cobs_packet) when is_binary(cobs_packet) do
    with {:ok, raw} <- cobs_decode(cobs_packet),
         true <- byte_size(raw) >= 6 || {:error, :frame_too_short},
         body_len = byte_size(raw) - 2,
         <<body::binary-size(^body_len), expected_crc::16-little>> = raw,
         true <- crc16(body) == expected_crc || {:error, :bad_crc} do
      decode_body(body)
    else
      {:error, _} = err -> err
      _ -> {:error, :bad_header}
    end
  end

  defp decode_body(
         <<@magic::32-little, @version::16-little, type_code::16-little, flags::16-little,
           service_id::16-little, operation_id::16-little, _reserved::16-little,
           session_id::32-little, trans_id::64-little, payload_len::32-little,
           payload::binary>>
       )
       when byte_size(payload) == payload_len do
    {:ok,
     %{
       profile: :full,
       type: Map.get(@msg_names, type_code, {:unknown, type_code}),
       flags: flags,
       service_id: service_id,
       operation_id: operation_id,
       session_id: session_id,
       trans_id: trans_id,
       payload: payload
     }}
  end

  defp decode_body(<<0x31, _::binary>> = body) when byte_size(body) < @header_size do
    {:error, :frame_too_short}
  end

  defp decode_body(<<0xA::4, type_code::4, service_id::8, operation_id::8, tid_lo::8, rest::binary>>)
       when type_code in 1..7 do
    {flags, payload} =
      case Map.fetch!(@msg_names, type_code) do
        :error ->
          case rest do
            <<err_code::8, _::binary>> -> {err_code, <<>>}
            <<>> -> {0, <<>>}
          end

        _ ->
          {0, rest}
      end

    {:ok,
     %{
       profile: :compact,
       type: Map.fetch!(@msg_names, type_code),
       flags: flags,
       service_id: service_id,
       operation_id: operation_id,
       session_id: 0,
       trans_id: tid_lo,
       payload: payload
     }}
  end

  defp decode_body(_), do: {:error, :bad_header}
end
