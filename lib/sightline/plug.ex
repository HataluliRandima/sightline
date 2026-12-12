defmodule Sightline.Plug do
  @moduledoc """
  Serves the toolbar and puts it on every HTML page (FR17–FR20).

  Add it to the endpoint, before the router, in the code-reloading block:

      if code_reloading? do
        plug Sightline.Plug
        # ...
      end

  While Sightline is attached (`Sightline.attach/1`), it:

    * adds `<sightline-toolbar>` and its script before `</body>` of every
      HTML response, with an id for the page, so the toolbar shows the
      request that rendered the page and the LiveViews on it
    * answers under `/__sightline`: the toolbar's script, a Server-Sent
      Events stream of units of work, and the detail of one unit

  The toolbar uses its own `EventSource` connection and renders in a shadow
  DOM: it does not touch the app's LiveSocket, CSS or JavaScript (FR22,
  DESIGN.md section 3). When Sightline is not attached, the plug does
  nothing and `/__sightline` answers 404.

  ## Local clients only

  The toolbar shows the SQL your app runs, so by default only requests from
  this machine (a loopback address) get it (NFR5). Other clients get pages
  without the toolbar, and `/__sightline` answers them 403. This matters
  when the dev server listens on every interface, as it often does in
  containers.

  When the browser reaches the server through a container's port mapping,
  requests can arrive from the container network's gateway rather than from
  a loopback address. To show the toolbar to every client that can reach the
  server:

      plug Sightline.Plug, allow_remote: true

  ## Content Security Policy

  Under a CSP that uses nonces, the toolbar's script needs the page's
  nonce (FR22). The plug reads it from `conn.assigns.csp_nonce`, or from
  the assign you name, and puts it on the script it adds:

      plug Sightline.Plug, csp_nonce_assign: :my_nonce

  The toolbar's styles are a constructable stylesheet, which needs no
  `'unsafe-inline'`, and its requests go to the app's own origin, so the
  policy needs `connect-src 'self'` (or `default-src 'self'`).
  """

  @behaviour Plug

  import Plug.Conn

  alias Sightline.Toolbar.{Editor, JSON, Stream}

  @prefix "__sightline"

  @script_path Path.expand("../../priv/static/sightline/toolbar.js", __DIR__)
  @external_resource @script_path
  @script File.read!(@script_path)
  @script_version @script
                  |> :erlang.md5()
                  |> Base.url_encode64(padding: false)
                  |> binary_part(0, 10)

  @impl true
  def init(opts), do: Keyword.validate!(opts, allow_remote: false, csp_nonce_assign: :csp_nonce)

  @impl true
  def call(%Plug.Conn{path_info: [@prefix | rest]} = conn, opts) do
    cond do
      not Sightline.attached?() -> conn |> send_resp(404, "") |> halt()
      not allowed?(conn, opts) -> conn |> forbidden() |> halt()
      true -> serve(conn, rest)
    end
  end

  def call(conn, opts) do
    if Sightline.attached?() do
      close_stale()

      if allowed?(conn, opts) do
        page = 12 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

        nonce_key = opts[:csp_nonce_assign]

        conn
        |> put_private(:sightline_page, page)
        |> register_before_send(&inject(&1, page, nonce_key))
      else
        conn
      end
    else
      conn
    end
  end

  ## Who gets the toolbar (NFR5)

  defp allowed?(conn, opts), do: opts[:allow_remote] == true or loopback?(conn.remote_ip)

  @doc false
  def loopback?({127, _, _, _}), do: true
  def loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  # an IPv4 loopback address mapped into IPv6, ::ffff:127.x.x.x
  def loopback?({0, 0, 0, 0, 0, 0xFFFF, high, _}) when high in 0x7F00..0x7FFF, do: true
  def loopback?(_), do: false

  defp forbidden(conn) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(
      403,
      "Sightline shows the toolbar only to requests from this machine. " <>
        "To show it to other clients: plug Sightline.Plug, allow_remote: true\n"
    )
  end

  # A new request on a connection whose previous request never ended (its
  # router pipeline raised, so Phoenix emitted no stop): close those units
  # as failed, so this request does not nest under them.
  defp close_stale do
    max_in_flight =
      case :persistent_term.get({Sightline, :attach_config}, nil) do
        {config, _apps} -> config.max_in_flight
        nil -> 10_000
      end

    for id <- Sightline.Capture.Attribution.clear_stale() do
      Sightline.Capture.Shedder.notify({:sightline, :stop, id, 0, :exception}, max_in_flight)
    end
  rescue
    # the request matters more than the toolbar (FR3)
    _ -> :ok
  end

  ## Injection

  @doc false
  def inject(conn, page, nonce_key \\ nil)

  def inject(%Plug.Conn{status: 200, resp_body: body} = conn, page, nonce_key)
      when body != nil do
    if html?(conn) do
      body = IO.iodata_to_binary(body)

      case :binary.matches(body, "</body>") do
        [] ->
          conn

        matches ->
          {at, _} = List.last(matches)
          head = binary_part(body, 0, at)
          tail = binary_part(body, at, byte_size(body) - at)
          %{conn | resp_body: [head, snippet(conn, page, nonce(conn, nonce_key)), tail]}
      end
    else
      conn
    end
  rescue
    # the page matters more than the toolbar (FR3)
    _ -> conn
  end

  def inject(conn, _page, _nonce_key), do: conn

  defp html?(conn) do
    Enum.any?(get_resp_header(conn, "content-type"), &String.starts_with?(&1, "text/html"))
  end

  defp snippet(conn, page, nonce) do
    base = base(conn)

    nonce_attr =
      if nonce, do: ~s( nonce="#{Plug.HTML.html_escape(nonce)}"), else: ""

    ~s(<sightline-toolbar data-page="#{page}" data-base="#{base}"></sightline-toolbar>) <>
      ~s(<script src="#{base}/toolbar.js?v=#{@script_version}"#{nonce_attr} defer></script>)
  end

  # FR22: the page's CSP nonce, from the assign the app keeps it in
  defp nonce(_conn, nil), do: nil

  defp nonce(conn, key) do
    case conn.assigns do
      %{^key => nonce} when is_binary(nonce) and nonce != "" -> nonce
      _ -> nil
    end
  end

  defp base(conn), do: "/" <> Enum.join(conn.script_name ++ [@prefix], "/")

  ## Endpoints under /__sightline

  defp serve(%Plug.Conn{method: "GET"} = conn, ["toolbar.js"]) do
    conn
    |> put_resp_content_type("text/javascript")
    |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
    |> send_resp(200, @script)
    |> halt()
  end

  defp serve(%Plug.Conn{method: "GET"} = conn, ["events"]) do
    conn = fetch_query_params(conn)
    sockets = conn.query_params |> Map.get("sockets", "") |> String.split(",", trim: true)
    filter = %{page: conn.query_params["page"], sockets: Enum.take(sockets, 50)}
    conn |> Stream.run(filter) |> halt()
  end

  defp serve(%Plug.Conn{method: "GET"} = conn, ["units", id]) do
    with {:ok, unit_id} <- JSON.parse_id(id),
         %Sightline.Unit{} = unit <- Sightline.unit(unit_id) do
      json(conn, 200, JSON.detail(unit, Editor.template()))
    else
      _ -> json(conn, 404, %{error: "unit not found"})
    end
    |> halt()
  end

  defp serve(conn, _path), do: conn |> send_resp(404, "") |> halt()

  defp json(conn, status, data) do
    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(status, Phoenix.json_library().encode_to_iodata!(data))
  end
end
