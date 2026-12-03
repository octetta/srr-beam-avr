defmodule SrrAvrTest do
  use ExUnit.Case

  alias SrrAvr.{Client, Wire}

  @sim_path Path.expand("../../../build/avr_sim", __DIR__)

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

    # Invalid operation returns AVR error frame
    assert {:error, {:avr_error, 0}} = Client.request(avr, 1, 0x7F, <<>>)

    assert :ok = Client.stop(avr)
  end
end
