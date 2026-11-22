# WasmCodegen: isequal(::Float32, ::Float32) (the `fpiseq` intrinsic) on a value narrowed from a Union
using WasmCodegen
cfg = WasmCodegen.Config(; host = :wasi, trim = :safe, verify = :error, on_unsupported = :error, shell_first_mutables = true)
struct S; a::Union{Nothing, Float32}; b::Union{Nothing, Float32}; end
const R = Ref(S(1f0, nothing))
c1(y::Float32) = (x = R[].a; x isa Float32 ? isequal(x, y) : false)
c2(y::Float32) = isequal(R[].a, y)
c3(y::Float32) = isequal((R[].a, R[].b), (y, nothing))
const T = Ref{Tuple{Union{Nothing,Float32},Union{Nothing,Float32}}}((1f0, nothing))
c4(y::Float32) = isequal(T[], (y, nothing))
for (k, f) in enumerate((c1, c2, c3, c4))
    r = try
        c = WasmCodegen.compile([WasmCodegen.Entry(f, (Float32,); name = "f")]; config = cfg)
        "ok, $(length(c.bytes)) bytes"
    catch e
        string(typeof(e), ": ", first(sprint(showerror, e), 300))
    end
    println("c$k: ", r)
end
