defmodule Untangle.Test do
  use ExUnit.Case
  import Untangle

  doctest Untangle

  def value(), do: :a_value

  @tag capture_log: false
  test "untangles" do
    Logger.configure(level: :debug)

    dump(value())
    dump(value(), "testing dump with label")

    debug(value())
    debug(value(), "testing debug with label")

    info(value())
    info(value(), "testing info with label")

    warn(value())
    warn(value(), "testing warn with label")

    assert :a_value = notice(value())
    assert :a_value = notice(value(), "testing notice with label")

    assert {:error, :a_value} = error(value())
    assert {:error, "testing error with label"} = error(value(), "testing error with label")
    assert {:error, :a_value} = error({:error, value()})

    assert {:error, "testing error tuple with label"} =
             error({:error, value()}, "testing error tuple with label")

    maybe_dbg(value(), "do not debug", [])
    maybe_dbg(value(), "optionally debug", debug: true)

    maybe_info(value(), "not verbose", [])
    maybe_info(value(), "verbose", verbose: true)

    smart(value(), "no smart debugging", [])

    dbg(:dbg_value)

    Logger.configure(level: :info)
  end

  describe "a literal zero-arity fn as the first argument" do
    import ExUnit.CaptureLog

    setup do
      prev = Logger.level()
      on_exit(fn -> Logger.configure(level: prev) end)
      :ok
    end

    test "debug logs the value of the body, not the fn, and returns it" do
      Logger.configure(level: :debug)

      log =
        capture_log(fn ->
          assert 3 == debug(fn -> length([1, 2, 3]) end, "n")
        end)

      assert log =~ "n: "
      assert log =~ "3"
      refute log =~ "#Function"
    end

    test "debug does not run the body when the level is disabled" do
      Logger.configure(level: :error)
      me = self()

      result =
        debug(
          fn ->
            send(me, :body_ran)
            1
          end,
          "n"
        )

      assert is_function(result, 0)
      refute_received :body_ran
    end

    test "info logs the value and skips the body when disabled" do
      Logger.configure(level: :info)
      log = capture_log(fn -> assert 3 == info(fn -> length([1, 2, 3]) end, "n") end)
      assert log =~ "n: 3"

      Logger.configure(level: :error)
      me = self()
      info(fn -> send(me, :body_ran) end, "n")
      refute_received :body_ran
    end

    test "a variable holding a fn is passed through uncalled" do
      Logger.configure(level: :debug)
      me = self()

      f = fn ->
        send(me, :body_ran)
        :x
      end

      capture_log(fn -> assert f == debug(f, "f") end)
      refute_received :body_ran
    end
  end

  describe "log_truncate_limit/1" do
    setup do
      prev_truncate = Application.get_env(:logger, :truncate)
      prev_console = Application.get_env(:logger, :console)

      on_exit(fn ->
        Application.put_env(:logger, :truncate, prev_truncate)
        Application.put_env(:logger, :console, prev_console)
      end)

      %{console: prev_console || []}
    end

    test "prefers the console handler's :truncate", %{console: console} do
      Application.put_env(:logger, :console, Keyword.put(console, :truncate, 500))
      Application.put_env(:logger, :truncate, 9999)
      assert log_truncate_limit() == 500
    end

    test "falls back to the top-level :logger :truncate", %{console: console} do
      Application.put_env(:logger, :console, Keyword.delete(console, :truncate))
      Application.put_env(:logger, :truncate, 1234)
      assert log_truncate_limit() == 1234
    end

    test "passes through :infinity", %{console: console} do
      Application.put_env(:logger, :console, Keyword.delete(console, :truncate))
      Application.put_env(:logger, :truncate, :infinity)
      assert log_truncate_limit() == :infinity
    end

    test "uses the default when unset", %{console: console} do
      Application.put_env(:logger, :console, Keyword.delete(console, :truncate))
      Application.delete_env(:logger, :truncate)
      assert log_truncate_limit(4242) == 4242
    end
  end

  describe "slice_to_log_limit/2" do
    setup do
      prev_truncate = Application.get_env(:logger, :truncate)
      prev_console = Application.get_env(:logger, :console)

      Application.put_env(:logger, :console, Keyword.delete(prev_console || [], :truncate))
      Application.put_env(:logger, :truncate, 1000)

      on_exit(fn ->
        Application.put_env(:logger, :truncate, prev_truncate)
        Application.put_env(:logger, :console, prev_console)
      end)

      :ok
    end

    test "slices an oversized string down to the limit" do
      assert String.length(slice_to_log_limit(String.duplicate("x", 5000))) == 1000
    end

    test "leaves short strings untouched" do
      assert slice_to_log_limit("short") == "short"
    end

    test "reserves room so the rest of the log line (e.g. a stacktrace) survives" do
      trace = String.duplicate("t", 700)
      sliced = slice_to_log_limit(String.duplicate("b", 5000), reserved: String.length(trace))

      assert String.length(sliced) == 300
      assert String.length(sliced) + String.length(trace) <= 1000
    end

    # the bug: a huge banner + the stacktrace after it overflows Logger's :truncate, so the trace
    # (the actionable tail) gets cut off. Slicing the banner keeps the whole line within budget.
    test "keeps banner + trace within budget where the raw concatenation would overflow" do
      banner = String.duplicate("b", 5000)
      trace = String.duplicate("t", 700)

      assert String.length(banner <> trace) > 1000

      assert String.length(slice_to_log_limit(banner, reserved: String.length(trace)) <> trace) <=
               1000
    end

    test "keeps a floor of the string's head even when reserved exceeds the limit" do
      # reserved (2000) > limit (1000): the banner still shows its first 200 chars
      assert String.length(slice_to_log_limit(String.duplicate("b", 5000), reserved: 2000)) == 200
    end

    test "does not slice when truncation is disabled" do
      Application.put_env(:logger, :truncate, :infinity)
      big = String.duplicate("x", 5000)
      assert slice_to_log_limit(big) == big
    end

    # the frame that raised carries its call's arguments, and one of them (a LiveView socket) used to be inspected in full, filling the budget and cutting off every frame after it
    test "a frame called with a huge argument leaves room for the frames after it" do
      huge = %{data: String.duplicate("x", 5000)}

      trace = [
        {Foo, :bar, [huge], [file: ~c"lib/foo.ex", line: 1]}
        | for(n <- 1..5, do: {Foo, :"baz#{n}", 1, [file: ~c"lib/foo.ex", line: n]})
      ]

      formatted = format_stacktrace(trace)

      assert String.length(formatted) <= 1000
      assert formatted =~ "Foo.bar(%{data: \"xxx"
      assert formatted =~ "Foo.baz5/1 @ lib/foo.ex:5"
    end
  end

  describe "smart/3" do
    import ExUnit.CaptureLog

    setup do
      prev = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: prev) end)
      :ok
    end

    # opaque to the type checker, so the macro expansion sees an unknown type
    defp opaque(x), do: Process.get(:__untangle_never_set__, x)

    test "logs nothing and returns the value when :debug is off" do
      log = capture_log(fn -> assert [1, 2] == smart(opaque([1, 2]), "lbl", []) end)
      assert log == ""
    end

    test "inspects the value when :verbose" do
      log =
        capture_log(fn ->
          assert %{a: 1} == smart(opaque(%{a: 1}), "lbl", debug: true, verbose: true)
        end)

      assert log =~ "lbl: %{a: 1}"
    end

    test "logs the length of a list" do
      log =
        capture_log(fn -> assert [1, 2, 3] == smart(opaque([1, 2, 3]), "lbl", debug: true) end)

      assert log =~ "lbl (length): 3"
    end

    test "logs only the struct name of a struct" do
      log =
        capture_log(fn ->
          assert %URI{} == smart(opaque(%URI{}), "lbl", debug: true)
        end)

      assert log =~ "lbl: %Elixir.URI{}"
    end

    test "logs the keys of a plain map" do
      log =
        capture_log(fn ->
          assert %{a: 1, b: 2} == smart(opaque(%{a: 1, b: 2}), "lbl", debug: true)
        end)

      assert log =~ ~r/lbl \(keys\): \[:(a, :b|b, :a)\]/
    end

    test "elides anything else" do
      log = capture_log(fn -> assert "str" == smart(opaque("str"), "lbl", debug: true) end)
      assert log =~ "lbl (inspect elided, pass `:verbose` to see)"
    end

    test "the label defaults to an empty string" do
      log = capture_log(fn -> assert :x == smart(opaque(:x), debug: true) end)
      assert log =~ " (inspect elided"
    end

    # collects the metadata of the events logged while it is installed
    def log(%{meta: meta}, %{config: %{pid: pid}}), do: send(pid, {:log_meta, meta})

    def smart_from_helper(),
      do: smart(opaque(:x), "lbl", debug: true)

    @smart_from_helper_line __ENV__.line - 2

    test "the log metadata points at the caller, not at Untangle" do
      id = :untangle_smart_meta_test
      :ok = :logger.add_handler(id, __MODULE__, %{config: %{pid: self()}})
      on_exit(fn -> :logger.remove_handler(id) end)

      capture_log(fn -> assert :x == smart_from_helper() end)

      assert_receive {:log_meta, meta}
      assert {__MODULE__, :smart_from_helper, 0} == meta.mfa
      assert meta.line == @smart_from_helper_line
      assert to_string(meta.file) =~ "untangle_test.exs"
    end

    test "a call site with a known type still returns the value and logs" do
      log = capture_log(fn -> assert "a string" == Untangle.Test.KnownTypes.smart_string() end)
      assert log =~ "lbl (inspect elided"
    end
  end

  describe "error/3" do
    import ExUnit.CaptureLog

    setup do
      prev = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: prev) end)
      :ok
    end

    defp opaque_error(x), do: Process.get(:__untangle_never_set__, x)

    test "wraps a string and logs it" do
      log = capture_log(fn -> assert {:error, "boom"} == error(opaque_error("boom")) end)
      assert log =~ "boom"
    end

    test "keeps an error tuple as is and logs its reason" do
      log = capture_log(fn -> assert {:error, :why} == error(opaque_error({:error, :why})) end)
      assert log =~ ":why"
    end

    test "wraps a non-error value" do
      log = capture_log(fn -> assert {:error, %{a: 1}} == error(opaque_error(%{a: 1})) end)
      assert log =~ "a: 1"
    end

    test "a label replaces the value in the returned tuple, and is logged with the value" do
      log =
        capture_log(fn ->
          assert {:error, "lbl"} == error(opaque_error(:val), "lbl")
        end)

      assert log =~ "lbl"
      assert log =~ ":val"
    end

    test "an error tuple with a label is returned with the label, like any other value" do
      log =
        capture_log(fn ->
          assert {:error, "lbl"} == error(opaque_error({:error, :why}), "lbl")
        end)

      assert log =~ "lbl: :why"
    end

    test "the logged location starts at the caller, not at a helper" do
      log = capture_log(fn -> error(opaque_error("boom")) end)

      assert log =~ ~s(Untangle.Test."test error/3 the logged location starts at the caller)
      refute log =~ "__error__"
    end

    test "trace_skip and trace_limit still choose the logged frames" do
      full = capture_log(fn -> error(opaque_error("boom"), "lbl", trace_limit: 1) end)

      skipped =
        capture_log(fn -> error(opaque_error("boom"), "lbl", trace_limit: 1, trace_skip: 1) end)

      assert full =~ "anonymous fn/0 in Untangle.Test"
      refute skipped =~ "anonymous fn/0 in Untangle.Test"
    end

    test "print_location: false leaves the location out" do
      log = capture_log(fn -> error(opaque_error("boom"), "lbl", print_location: false) end)

      assert log =~ "boom"
      refute log =~ "Untangle.Test"
    end

    test "when the level is disabled nothing is logged and the same tuples come back" do
      Logger.configure(level: :critical)

      log =
        capture_log(fn ->
          assert {:error, "boom"} == error(opaque_error("boom"))
          assert {:error, :why} == error(opaque_error({:error, :why}))
          assert {:error, "lbl"} == error(opaque_error(:val), "lbl")
        end)

      assert log == ""
    end

    test "call sites with a known type return the same tuples" do
      log =
        capture_log(fn ->
          assert {:error, "a string"} == Untangle.Test.KnownTypes.error_string()
          assert {:error, :x} == Untangle.Test.KnownTypes.error_tuple()
          assert {:error, "lbl"} == Untangle.Test.KnownTypes.error_label()
        end)

      # these call `error` in tail position, and their own frame must still be logged
      assert log =~ "Untangle.Test.KnownTypes.error_string/0"
      assert log =~ "Untangle.Test.KnownTypes.error_tuple/0"
    end
  end
end

defmodule Untangle.Test.KnownTypes do
  @moduledoc false
  # callers that hand the macros an argument of a type the compiler already knows
  import Untangle

  def smart_string, do: smart("a string", "lbl", debug: true)
  def error_string, do: error("a string")
  def error_tuple, do: error({:error, :x})
  def error_label, do: error({:error, :x}, "lbl")
end
