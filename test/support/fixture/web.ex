defmodule Fixture.Router do
  @moduledoc false
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :fetch_session
    plug :fetch_query_params
    plug :protect_from_forgery
    plug :put_root_layout, html: {Fixture.Layouts, :root}
    plug :assign_hostile, false
  end

  # the same pages under app CSS that tries to restyle everything (FR22)
  pipeline :hostile do
    plug :assign_hostile, true
  end

  scope "/" do
    pipe_through :browser

    live "/posts", Fixture.PostsLive
    live "/preloaded", Fixture.PreloadedLive
    get "/plain/posts", Fixture.PostController, :index
  end

  # a router pipeline that raises before the route runs: Phoenix emits no
  # stop for that request (DESIGN.md section 9)
  pipeline :boom do
    # (a pipeline compiles to a function of its own name, so the plug
    # function needs another one)
    plug :planted_crash
  end

  scope "/boom" do
    pipe_through [:browser, :boom]

    get "/", Fixture.PostController, :index
  end

  def planted_crash(_conn, _opts), do: raise("planted pipeline crash")

  scope "/hostile" do
    pipe_through [:browser, :hostile]

    live "/posts", Fixture.PostsLive, as: :hostile_posts
  end

  # a page under a strict, nonce-based Content Security Policy (FR22)
  scope "/csp" do
    pipe_through :browser

    get "/posts", Fixture.CspController, :index
  end

  def assign_hostile(conn, hostile?), do: Plug.Conn.assign(conn, :hostile, hostile?)
end

defmodule Fixture.EndpointPlugs do
  @moduledoc false
  # The fixture endpoint's pipeline, shared by Fixture.Endpoint (tests
  # without a server) and Fixture.BrowserEndpoint (browser tests over HTTP).
  defmacro __using__(opts) do
    sightline? = Keyword.get(opts, :sightline, true)

    quote do
      @session_options [store: :cookie, key: "_fixture", signing_salt: "sightline-fx"]

      socket "/live", Phoenix.LiveView.Socket,
        websocket: [connect_info: [session: @session_options]]

      # Phoenix's and LiveView's own browser scripts, for the root layout
      plug Plug.Static, at: "/assets", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)

      plug Plug.Static,
        at: "/assets",
        from: {:phoenix_live_view, "priv/static"},
        only: ~w(phoenix_live_view.min.js)

      # where an app puts it: before the router (FR1)
      if unquote(sightline?), do: plug(Sightline.Plug)

      plug Plug.Session, @session_options
      plug Fixture.Router
    end
  end
end

defmodule Fixture.Endpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :sightline
  use Fixture.EndpointPlugs
end

defmodule Fixture.PlainEndpoint do
  @moduledoc false
  # The same app without Sightline.Plug: the overhead benchmark's baseline
  # for pages (NFR1)
  use Phoenix.Endpoint, otp_app: :sightline
  use Fixture.EndpointPlugs, sightline: false
end

defmodule Fixture.BrowserEndpoint do
  @moduledoc false
  use Phoenix.Endpoint, otp_app: :sightline
  use Fixture.EndpointPlugs
end

defmodule Fixture.Layouts do
  @moduledoc false
  use Phoenix.Component

  # A real page: Phoenix and LiveView's JavaScript connect a LiveSocket, as in
  # an app, so browser tests see the toolbar beside a working LiveView.
  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="csrf-token" content={Phoenix.Controller.get_csrf_token()} />
        <title>Fixture</title>
        <style :if={@hostile}>
          * { font-family: "Comic Sans MS", cursive !important; color: rgb(255, 0, 0) !important;
              line-height: 3 !important; letter-spacing: 4px !important; text-transform: uppercase !important; }
          button { background: rgb(0, 255, 0) !important; border: 6px solid rgb(0, 0, 255) !important;
                   padding: 24px !important; font-size: 30px !important; }
          pre, ol, li, div, span { margin: 40px !important; padding: 40px !important; }
        </style>
        <script src="/assets/phoenix.min.js"></script>
        <script src="/assets/phoenix_live_view.min.js"></script>
        <script>
          document.addEventListener("DOMContentLoaded", function () {
            var token = document.querySelector("meta[name='csrf-token']").getAttribute("content");
            window.liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {params: {_csrf_token: token}});
            window.liveSocket.connect();
          });
        </script>
      </head>
      <body>
        <%= @inner_content %>
      </body>
    </html>
    """
  end
end

defmodule Fixture.ErrorHTML do
  @moduledoc false
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end

defmodule Fixture.CspController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]

  alias Fixture.{Author, Post, Repo}

  # A plain page with a strict CSP: scripts need the nonce, no inline
  # styles, requests only to the page's own origin. The nonce is kept in
  # conn.assigns.csp_nonce, where Sightline.Plug looks by default;
  # `?nonce=0` keeps it from Sightline, so the policy must block the toolbar.
  def index(conn, params) do
    nonce = 16 |> :crypto.strong_rand_bytes() |> Base.encode64()
    conn = if params["nonce"] == "0", do: conn, else: assign(conn, :csp_nonce, nonce)

    posts = Repo.all(Post)
    for post <- posts, do: Repo.get(Author, post.author_id)

    conn
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; script-src 'nonce-#{nonce}' 'strict-dynamic'; " <>
        "style-src 'self'; connect-src 'self'"
    )
    |> html(
      ~s(<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>CSP</title></head>) <>
        ~s(<body><p id="page">#{length(posts)} posts</p></body></html>)
    )
  end
end

defmodule Fixture.PostController do
  @moduledoc false
  use Phoenix.Controller, formats: [:html]

  alias Fixture.{Author, Post, Repo}

  # P6: an N+1 in a plain controller action (HTTP request unit, FR6)
  def index(conn, _params) do
    posts = Repo.all(Post)
    # sightline:P6
    names = Enum.map(posts, fn post -> Repo.get(Author, post.author_id).name end)
    text(conn, Enum.join(names, ","))
  end
end

defmodule Fixture.Helpers do
  @moduledoc false
  # FR8: a query behind two app-level helpers. `inner/0` calls the repo in
  # tail position, so the BEAM replaces its frame: the innermost app frame on
  # the stack is `middle/0`'s line (HELPERS_CALLER), not HELPERS. This is how
  # every `def list_x, do: Repo.all(...)` context function behaves.
  alias Fixture.{Post, Repo}

  def outer, do: {:outer, middle()}
  # sightline:HELPERS_CALLER
  defp middle, do: {:middle, inner()}
  # sightline:HELPERS
  defp inner, do: Repo.all(Post)
end

defmodule Fixture.LibChain do
  @moduledoc false
  # FR8 depth probe: `n` frames that the call-site resolver is told to treat
  # as library code (not the app's own modules) between the app's call and
  # the repo. Each level is a distinct function called in non-tail position:
  # plain recursion would not do, because the BEAM collapses consecutive
  # frames with the same return address into one.
  alias Fixture.{Post, Repo}

  def call(n) when n in 0..12, do: apply(__MODULE__, :"level_#{n}", [])

  def level_0, do: Repo.all(Post)

  for i <- 1..12 do
    def unquote(:"level_#{i}")(), do: {:lib, unquote(:"level_#{i - 1}")()}
  end
end

defmodule Fixture.PostsLive do
  @moduledoc false
  # The planted scenarios of the fixture manifest (Fixture.Expectations).
  # Every line that issues a query under test carries a `# sightline:<ID>`
  # marker so tests can assert exact call sites (FR8) without hardcoding line
  # numbers.
  use Phoenix.LiveView

  import Ecto.Query

  alias Fixture.{Author, Comment, Post, Repo, Tag}

  @impl true
  def mount(_params, _session, socket) do
    # sightline:MOUNT
    posts = Repo.all(from p in Post, order_by: p.id)

    if connected?(socket) do
      # P1: comments loaded one post at a time (FR11's acceptance example)
      # sightline:P1
      _ = Enum.map(posts, fn post -> Repo.preload(post, :comments) end)
    end

    {:ok, assign(socket, posts: posts, show_badges: false, show_cards: false, result: nil)}
  end

  @impl true
  def handle_params(%{"view" => "paged"}, _uri, socket) do
    # N3: the same query shape from three different call sites (pagination)
    # sightline:N3a
    page1 = Repo.all(from p in Post, order_by: p.id, limit: 3, offset: 0)
    # sightline:N3b
    page2 = Repo.all(from p in Post, order_by: p.id, limit: 3, offset: 3)
    # sightline:N3c
    page3 = Repo.all(from p in Post, order_by: p.id, limit: 3, offset: 6)
    {:noreply, assign(socket, result: length(page1 ++ page2 ++ page3))}
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("save", %{"id" => id}, socket) do
    # X1: FR6's acceptance example, one query inside handle_event("save", ...)
    # sightline:X1
    post = Repo.get!(Post, id)
    {:noreply, assign(socket, result: post.id)}
  end

  def handle_event("load_authors", _params, socket) do
    # P2: one author lookup per post
    # sightline:P2
    authors = Enum.map(socket.assigns.posts, fn p -> Repo.get(Author, p.author_id) end)
    {:noreply, assign(socket, result: length(authors))}
  end

  def handle_event("stats", _params, socket) do
    # P5: per-post queries run in Task.async children (FR7)
    counts =
      socket.assigns.posts
      |> Enum.map(fn post ->
        Task.async(fn ->
          # sightline:P5
          Repo.aggregate(from(c in Comment, where: c.post_id == ^post.id), :count)
        end)
      end)
      |> Task.await_many()

    {:noreply, assign(socket, result: Enum.sum(counts))}
  end

  def handle_event("preload_all", _params, socket) do
    # N2: one preload of two associations; Ecto runs the two association
    # queries in parallel preloader tasks (FR7, FR8)
    # sightline:N2
    posts = Repo.preload(socket.assigns.posts, [:comments, :tags])
    {:noreply, assign(socket, result: length(posts))}
  end

  def handle_event("twice", _params, socket) do
    # N4: the same call site twice, below the N+1 threshold of 3
    # sightline:N4
    loaded = for post <- Enum.take(socket.assigns.posts, 2), do: Repo.preload(post, :comments)
    {:noreply, assign(socket, result: length(loaded))}
  end

  def handle_event("dup", _params, socket) do
    # N5: the same SQL with the same parameters twice (FR13), not an N+1
    [first | _] = socket.assigns.posts
    # sightline:N5a
    a = Repo.get(Post, first.id)
    # sightline:N5b
    b = Repo.get(Post, first.id)
    {:noreply, assign(socket, result: a.id == b.id)}
  end

  def handle_event("bulk_insert", _params, socket) do
    # N6: inserts in a loop inside a transaction; writes are not analysed
    # (spec decision, DESIGN.md section 6)
    {:ok, tags} =
      Repo.transaction(fn ->
        # sightline:N6
        for i <- 1..5, do: Repo.insert!(%Tag{name: "bulk-#{i}"})
      end)

    {:noreply, assign(socket, result: length(tags))}
  end

  def handle_event("badges", _params, socket),
    do: {:noreply, assign(socket, show_badges: true)}

  def handle_event("cards", _params, socket),
    do: {:noreply, assign(socket, show_cards: true)}

  def handle_event("crash", _params, socket) do
    # sightline:CRASH
    _ = Repo.get(Post, hd(socket.assigns.posts).id)
    raise "planted crash"
  end

  def handle_event("helpers", _params, socket) do
    {:noreply, assign(socket, result: Fixture.Helpers.outer())}
  end

  def handle_event("lib_chain", %{"n" => n}, socket) do
    n = if is_binary(n), do: String.to_integer(n), else: n
    # sightline:LIB_CHAIN
    {:noreply, assign(socket, result: Fixture.LibChain.call(n))}
  end

  def handle_event("no_stack", _params, socket) do
    # sightline:NO_STACK
    posts = Fixture.RepoNoStack.all(Post)
    {:noreply, assign(socket, result: length(posts))}
  end

  def handle_event("no_stack_loop", _params, socket) do
    # P9: an N+1 through a repo without stacktrace: true. There is no call
    # site, so its queries are grouped by fingerprint alone (FR11).
    authors =
      Enum.map(socket.assigns.posts, fn p ->
        # sightline:P9
        Fixture.RepoNoStack.get(Author, p.author_id)
      end)

    {:noreply, assign(socket, result: length(authors))}
  end

  @impl true
  def handle_info(:refresh, socket) do
    # P4: an N+1 in handle_info, which LiveView does not instrument (DESIGN.md
    # section 1); it must land in the LiveView's "Other" unit (FR6)
    # sightline:P4
    authors = Enum.map(socket.assigns.posts, fn p -> Repo.get(Author, p.author_id) end)
    {:noreply, assign(socket, result: length(authors))}
  end

  # P7: a function component that queries per row, run during render
  def author_badge(assigns) do
    # sightline:P7
    author = Repo.get(Author, assigns.author_id)
    assigns = assign(assigns, :name, author.name)

    ~H"""
    <span class="badge"><%= @name %></span>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="posts">
      <nav>
        <button id="load-authors" phx-click="load_authors">Load authors</button>
        <button id="dup" phx-click="dup">Duplicate</button>
        <button id="preload-all" phx-click="preload_all">Preload all</button>
      </nav>
      <p :for={post <- @posts} id={"post-#{post.id}"}>
        <%= post.title %>
        <.author_badge :if={@show_badges} author_id={post.author_id} />
      </p>
      <div :if={@show_cards}>
        <.live_component
          :for={post <- @posts}
          module={Fixture.CommentCard}
          id={"card-#{post.id}"}
          post={post}
        />
      </div>
      <span id="result"><%= inspect(@result) %></span>
    </div>
    """
  end
end

defmodule Fixture.CommentCard do
  @moduledoc false
  use Phoenix.LiveComponent

  import Ecto.Query

  alias Fixture.{Author, Comment, Repo}

  @impl true
  def update(assigns, socket) do
    # P3: each component instance loads its post's author in update/2
    # sightline:P3
    author = Repo.get(Author, assigns.post.author_id)
    {:ok, socket |> assign(assigns) |> assign(:author, author)}
  end

  @impl true
  def handle_event("like", _params, socket) do
    comments = Repo.all(from c in Comment, where: c.post_id == ^socket.assigns.post.id)
    # P8: one author lookup per comment in a LiveComponent event
    # sightline:P8
    Enum.each(comments, fn c -> Repo.get(Author, c.author_id) end)
    {:noreply, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}><%= @author.name %></div>
    """
  end
end

defmodule Fixture.PreloadedLive do
  @moduledoc false
  use Phoenix.LiveView

  alias Fixture.{Post, Repo}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      # N1: the preloaded version of P1, two queries in total
      # sightline:N1
      posts = Post |> Repo.all() |> Repo.preload(:comments)
      {:ok, assign(socket, count: length(posts))}
    else
      {:ok, assign(socket, count: 0)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <span id="count"><%= @count %></span>
    """
  end
end
