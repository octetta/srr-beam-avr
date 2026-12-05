defmodule SrrAvr.Supervisor do
  @moduledoc """
  OTP Supervisor pairing `SRR.Client` and `SrrAvr.Web` under `:one_for_one`.
  If the `SRR.Client` process crashes (or is killed live on stage), OTP restarts it
  automatically while the web UI stays up.
  """

  use Supervisor

  def start_link(opts \\ []) do
    {sup_opts, init_opts} = Keyword.split(opts, [:name])
    Supervisor.start_link(__MODULE__, init_opts, sup_opts)
  end

  @impl true
  def init(opts) do
    client_name = Keyword.get(opts, :client_name, SrrAvr.Client)
    transport = Keyword.get(opts, :transport, SrrAvr.default_transport())
    profile = Keyword.get(opts, :profile, SrrAvr.default_profile())
    port = Keyword.get(opts, :port, 4000)
    web_name = Keyword.get(opts, :web_name, SrrAvr.Web)

    children = [
      {SRR.Client,
       name: client_name, transport: transport, profile: profile, dtr_wait: true, wire_tap: true},
      {SrrAvr.Web, name: web_name, port: port, client: client_name}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
