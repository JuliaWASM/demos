# WasmCodegen: GridLayoutBase.update!(::GridLayout) compiles to invalid Wasm (WasmValidationError)
using WasmCodegen, WasmCompat, Makie
const GridLayoutBase = Makie.GridLayoutBase
using .GridLayoutBase: GridLayout
# (on_unsupported = :warn: :error stops at the first trim failure)
cfg = WasmCodegen.Config(; host = :wasi, trim = :safe, verify = :warn, on_unsupported = :warn, shell_first_mutables = true)
const GL = GridLayout()
WasmCompat.Observables.close_world!(@__MODULE__, GL)   # (Observables with the listeners present, statically dispatched)
relayout() = (GridLayoutBase.update!(GL); Int32(0))
r = try
    c = WasmCodegen.compile([WasmCodegen.Entry(relayout, (); name = "relayout")]; config = cfg)
    "ok, $(length(c.bytes)) bytes"
catch e
    string(typeof(e), ": ", first(sprint(showerror, e), 1500))
end
println("RESULT: ", r)
