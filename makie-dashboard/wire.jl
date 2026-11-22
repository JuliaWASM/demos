# Bonito's wire format for WGLMakie plot updates, written without dynamic dispatch.
#
# Natively, a plot update goes `plot_updates` -> `Bonito.LargeUpdate(Vector{Any})` -> `JSUpdateObservable` ->
# `SerializedMessage` -> `MsgPack.pack`, which dispatches on the run-time type of every value of the `Vector{Any}`.
# In Wasm (overlays below), `plot_updates` encodes each `[name, value]` pair where its type is still known (one
# generated call per field of the render object's NamedTuple), and the message around it is written here with
# MsgPack's own scalar methods. `build.jl` checks that the bytes equal Bonito's for the same update.
module Wire
import MsgPack, Bonito, WGLMakie, Makie, WasmCodegen
using WGLMakie: serialize_three, Sampler
const WASM = WasmCodegen.Runtime.WASM_METHODS

"An update's pairs, already packed (each `[name, value]`, `n` of them)."
struct Encoded
    n::Int
    bytes::Vector{UInt8}
end

# MsgPack headers (MsgPack.jl's formats: fix, 16-bit, 32-bit; big endian)
function be!(io::IO, x::Unsigned)
    for k in (sizeof(x) - 1):-1:0
        write(io, (x >> (8k)) % UInt8)
    end
    return
end
function le!(io::IO, x::Unsigned)
    for k in 0:(sizeof(x) - 1)
        write(io, (x >> (8k)) % UInt8)
    end
    return
end
function array_header!(io::IO, n::Int)
    if n < 16
        write(io, 0x90 | UInt8(n))
    elseif n <= typemax(UInt16)
        write(io, 0xdc); be!(io, UInt16(n))
    else
        write(io, 0xdd); be!(io, UInt32(n))
    end
    return
end
function map_header!(io::IO, n::Int)
    n < 16 || error("Wire: map too large")
    write(io, 0x80 | UInt8(n))
    return
end
ext_header!(io::IO, nbytes::Int, tag::Int8) = MsgPack.write_extension_header(io, nbytes, tag)

# JS typed arrays: Bonito's tags (`JSTypedArrayEltypes`, + 0x10)
const TYPED = (Int8, UInt8, Int16, UInt16, Int32, UInt32, Float32, Float64)
const TypedNum = Union{TYPED...}
for (i, T) in enumerate(TYPED)
    @eval tag(::Type{$T}) = $(Int8(i + 0x10))
end
bits(x::Union{Int8, UInt8}) = reinterpret(UInt8, x)
bits(x::Union{Int16, UInt16}) = reinterpret(UInt16, x)
bits(x::Union{Int32, UInt32, Float32}) = reinterpret(UInt32, x)
bits(x::Float64) = reinterpret(UInt64, x)
const ARRAY_TAG = Int8(99)

# values whose type is known where they are encoded
enc!(io::IO, x::Union{Nothing, Bool, Integer, Float32, Float64, String}) = (MsgPack.pack(io, x); nothing)
enc!(io::IO, x::Float16) = enc!(io, Float32(x))
enc!(io::IO, x::Symbol) = enc!(io, String(x))
function enc!(io::IO, x::AbstractVector{T}) where {T <: TypedNum}
    ext_header!(io, length(x) * sizeof(T), tag(T))
    for v in x
        le!(io, bits(v))
    end
    return
end
enc!(io::IO, x::AbstractVector{Float16}) = enc!(io, Float32.(x))
function enc!(io::IO, x::AbstractArray{T}) where {T <: Union{TypedNum, Float16}}
    E = T === Float16 ? Float32 : T
    dims = IOBuffer()
    enc!(dims, UInt32[size(x)...])
    dbytes = take!(dims)
    n = length(x) * sizeof(E)
    ext_header!(io, 1 + length(dbytes) + MsgPack.ext_header_size(n) + n, ARRAY_TAG)
    write(io, 0x92)
    write(io, dbytes)
    ext_header!(io, n, tag(E))
    for v in x
        le!(io, bits(convert(E, v)))
    end
    return
end
function enc!(io::IO, x::Tuple)
    array_header!(io, length(x))
    foreach(v -> enc!(io, v), x)
    return
end
@noinline unsupported(T) = error(string("Wire: no encoding for a value of type ", T))
enc!(io::IO, x::T) where {T} = unsupported(T)

# The order in which a `Dict{String,Any}` of these keys is iterated (natively, when this file is loaded:
# Bonito's messages are such Dicts)
keyorder(ks...) = Tuple(collect(keys(Dict{String, Any}(k => 0 for k in ks))))
const UNIFORM_KEYS = keyorder("value", "length")
const MESSAGE_KEYS = keyorder("payload", "id", "msg_type")

# One `[name, value]` pair of `WGLMakie.plot_updates`, for a value of a known type
function pair!(io::IO, name::Symbol, value)
    array_header!(io, 2)
    enc!(io, name === :uniform_strokewidth ? :strokewidth : name)
    if value isa Sampler
        array_header!(io, 2)
        enc!(io, Int32[size(value.data)...])
        enc!(io, serialize_three(value.data))
    elseif Makie.is_vector_attribute(value) && length(value) > 1 && all(x -> x == value[1], value)
        map_header!(io, 2)
        for k in UNIFORM_KEYS
            enc!(io, k)
            k == "value" ? enc!(io, serialize_three(value[1])) : enc!(io, length(value))
        end
    else
        enc!(io, serialize_three(value))
    end
    return 1
end
pair_if!(io::IO, name::Symbol, changed::Bool, value) =
    (changed && !isnothing(value) && !(name in (:space, :markerspace))) ? pair!(io, name, value) : 0
pair_if!(io::IO, name::Symbol, changed::Bool, value::AbstractDict) =
    changed ? error(string("Wire: no encoding for the dictionary of ", String(name))) : 0

@generated function encoded_updates(args::NamedTuple{names}, changed::NamedTuple) where {names}
    calls = [:(n += pair_if!(io, $(QuoteNode(k)), changed[$(QuoteNode(k))]::Bool, args[$(QuoteNode(k))])) for k in names]
    return quote
        io = IOBuffer()
        n = 0
        $(calls...)
        return n == 0 ? Any[] : Any[Encoded(n, take!(io))]
    end
end

# A whole UpdateObservable message, as `serialize_binary(SerializedMessage(session, msg))` with an empty cache
struct Session
    id::String
    type::String
end
function ext_wrap!(f, io::IO, tag::Int8)
    inner = IOBuffer()
    f(inner)
    bytes = take!(inner)
    ext_header!(io, length(bytes), tag)
    write(io, bytes)
    return
end
function message(s::Session, id::String, u::Encoded)::Vector{UInt8}
    io = IOBuffer()
    ext_wrap!(io, Int8(107)) do io
        array_header!(io, 4)
        enc!(io, s.id)
        enc!(io, s.type)
        ext_wrap!(io, Int8(18)) do io
            ext_wrap!(io, Int8(106)) do io
                array_header!(io, 3)
                enc!(io, s.id)
                enc!(io, s.type)
                ext_wrap!(io -> array_header!(io, 0), io, Int8(18))
            end
        end
        ext_wrap!(io, Int8(18)) do io
            map_header!(io, 3)
            for k in MESSAGE_KEYS
                enc!(io, k)
                if k == "payload"
                    array_header!(io, u.n)
                    write(io, u.bytes)
                elseif k == "id"
                    enc!(io, id)
                else
                    enc!(io, Bonito.UpdateObservable)
                end
            end
        end
    end
    return take!(io)
end

# Natively: Bonito's own serialization of the update (the reference)
function message(session::Bonito.Session, id::String, @nospecialize(data))::Vector{UInt8}
    msg = Dict{String, Any}("payload" => data, "id" => id, "msg_type" => Bonito.UpdateObservable)
    return Bonito.serialize_binary(Bonito.SerializedMessage(session, msg))
end
# ... and the same through this file's encoder (to check it natively)
function message_via_wire(session::Bonito.Session, id::String, data::Vector{Any})::Vector{UInt8}
    io = IOBuffer()
    for kv in data
        kv isa AbstractVector || error("Wire: update pair is not a vector")
        array_header!(io, 2)
        enc_any!(io, kv[1])
        enc_any!(io, kv[2])
    end
    sc = Bonito.SessionCache(session, Bonito.OrderedDict{String, Any}())
    return message(Session(sc.session_id, sc.session_type), id, Encoded(length(data), take!(io)))
end
# (native only: the run-time types of a Vector{Any})
function enc_any!(io::IO, @nospecialize(x))
    if x isa Vector{Any}
        array_header!(io, length(x)); foreach(v -> enc_any!(io, v), x)
    elseif x isa Dict{String, Any}
        map_header!(io, length(x))
        for (k, v) in x
            enc!(io, k); enc_any!(io, v)
        end
    else
        enc!(io, x)
    end
    return
end

# Wasm: plot updates are encoded where their types are known
Base.Experimental.@overlay WASM WGLMakie.plot_updates(args::NamedTuple, changed::NamedTuple) = encoded_updates(args, changed)
end
