# Wasm-only overrides (methods of WasmCodegen's overlay table: native code never sees them, so the native run stays
# the reference). Each one is labelled with the blocker class used in the report:
#   (a) upstream type fix — the same change would be a small PR to Makie/WGLMakie/Bonito
#   (b) build-time override — needs facts only known when the program is built
module Overrides
using WasmCodegen, Makie, WGLMakie
import Bonito
const WASM = WasmCodegen.Runtime.WASM_METHODS
using Makie: is_vector_attribute
using WGLMakie: serialize_three
const Sampler = WGLMakie.Sampler

# (WGLMakie's `plot_updates` is overlaid in wire.jl: it encodes the update where its types are known)

# (a) WGLMakie/src/plot-primitives.jl:87: `Bonito.LargeUpdate.data::Any`, so `isempty(values.data)` is dynamic.
# WGLMakie only ever puts a `Vector{Any}` there (plot_updates).
Base.Experimental.@overlay WASM function WGLMakie.update_values!(updater, values::Bonito.LargeUpdate)
    data = values.data
    data isa Vector{Any} && isempty(data) && return
    updater[] = values
    return
end

# (a) Makie/src/compute-plots.jl:70 `getproperty(plot, key)` tests `key in fieldnames(typeof(plot))`, which inference
# does not fold, so `plot.arg1[]` also covers `getfield(plot, f)[]` of every field; inference joins `plots::Vector{Plot}`
# and `deregister_callbacks::Vector{ObserverFunction}` to `Vector` (abstract element type), whose `getindex`
# WasmCodegen cannot compile (`memoryrefnew of MemoryRef`, class (c)). `hasfield` folds for a constant key.
Base.Experimental.@overlay WASM function Base.getproperty(plot::Makie.Plot, key::Symbol)
    hasfield(typeof(plot), key) && return getfield(plot, key)
    return getfield(plot, :attributes)[key]
end

# (a) ComputePipeline/src/ComputePipeline.jl:1150-1184 `set_result!` walks an edge's results recursively with a
# run-time index (`edge.outputs[i]`), so for an edge whose outputs have different types the output slot is a Union
# and `is_same_cached`/`setindex!` are dynamic. Unrolled over the results, each slot keeps its own type.
# (Drops the debug-only `LOG_NOTHING_SKIP` warning.)
const CP = Makie.ComputePipeline
function set_result_unrolled!(edge::CP.TypedEdge, result::Tuple)
    if @generated
        # (a result of unknown length, `Tuple{A, B, Vararg{C}}`: ComputePipeline's own recursion)
        Base.isvarargtype(last(result.parameters)) && return :(CP.set_result!(edge, Base.tail(result), 1, first(result)))
        N = fieldcount(result)
        calls = [:(set_one!(edge, $k, getfield(edge.outputs, $k), getfield(result, $k))) for k in 1:N]
        return Expr(:block, calls..., :(return))
    else
        # (a result type that is not a dispatch tuple, e.g. with a `Union` element: no generated body)
        return CP.set_result!(edge, Base.tail(result), 1, first(result))
    end
end
function set_one!(edge::CP.TypedEdge, i::Int, ref::Base.RefValue{T}, value) where {T}
    # (narrowed to the output's type: a callback inferred to return `Any` still stores a `T`)
    new_val = value isa Base.RefValue ? getfield(value, :x) : value
    if new_val isa CP.SkipUpdate || (new_val isa T && CP.is_same_cached(ref, new_val::T))
        edge.output_nodes[i].dirty = false
    elseif new_val isa T
        edge.output_nodes[i].dirty = true
        ref[] = new_val::T
    else
        wrong_result_type()
    end
    return
end
@noinline wrong_result_type() = error("ComputePipeline: an edge returned a value of another type than its output's")
# (results of known length; an abstract result keeps ComputePipeline's code)
Base.Experimental.@overlay WASM CP.set_result!(edge::CP.TypedEdge, result::Tuple{Any, Vararg{Any}}) =
    set_result_unrolled!(edge, result)

# (a) ComputePipeline/src/ComputePipeline.jl:1217-1223 `locked_resolve!(::TypedEdge)` builds the callback's inputs with
# `map(getindex, edge.inputs)`. Base's tuple `map` is unrolled for up to 31 elements only: an edge with 32+ inputs
# (meshscatter's WGLMakie render object has 32) gets a NamedTuple of abstract type, and every use in the callback is
# dynamic. Unrolled for any length.
# (edges of 32+ inputs only, by signature: the others keep ComputePipeline's method)
const Tuple32 = Tuple{ntuple(_ -> Any, 32)..., Vararg{Any}}
@generated function locked_resolve_unrolled!(edge::CP.TypedEdge{IT, OT}) where {IT, OT}
    inT = [eltype(fieldtype(IT, i)) for i in 1:fieldcount(IT)]
    invals = [:(getfield(edge.inputs, $i)[]) for i in 1:fieldcount(IT)]
    return quote
        any(edge.inputs_dirty) || return
        last = NamedTuple{CP.output_names(edge)}(map(getindex, edge.outputs))
        # (explicit field types: `NamedTuple{names}(t)` of a tuple with an `Any` element is abstract)
        CP.resolve_with_values!(edge, NamedTuple{$(fieldnames(IT)), Tuple{$(inT...)}}(($(invals...),)), last)
        return
    end
end
Base.Experimental.@overlay WASM CP.locked_resolve!(edge::CP.TypedEdge{<:NamedTuple{N, <:Tuple32} where {N}}) =
    locked_resolve_unrolled!(edge)

# (a) ComputePipeline/src/utils.jl:7 the `ExplicitUpdate` constructor's error message interpolates `should_update`, a
# variable that does not exist (it means `rule`): the message is a dynamic `print` of an undefined global.
@generated new_explicit_update(::Type{T}, data, rule::Symbol) where {T} = Expr(:new, T, :data, :rule)
Base.Experimental.@overlay WASM function (::Type{CP.ExplicitUpdate{T}})(data::T, rule::Symbol) where {T}
    rule in (:force, :auto, :deny) || error(string("Invalid value for should_update: :", rule, ". Must be :force, :auto or :deny"))
    return new_explicit_update(CP.ExplicitUpdate{T}, data, rule)
end

# (a) ComputePipeline/src/ComputePipeline.jl:535,1456 `with_edge` narrows to `Input{ComputeGraph}`, but the method
# instance compiled for `resolve!` there can be `resolve!(::Input)` (the UnionAll), whose `update_input_output!` call
# then misses StaticDispatch's `update_input_output!(::Input{ComputeGraph})` and takes the untyped default. Narrowed
# again here (the body is ComputePipeline's `locked_resolve!(::Input)`).
@noinline unexpected_input() = error("ComputePipeline: an Input that is not an Input{ComputeGraph}")
Base.Experimental.@overlay WASM function CP.locked_resolve!(input0::CP.Input)
    input0 isa CP.Input{CP.ComputeGraph} || unexpected_input()
    input = input0::CP.Input{CP.ComputeGraph}
    input.dirty || return
    CP.update_input_output!(input)
    input.dirty = false
    input.output.dirty = true
    for edge in input.dependents
        CP.mark_input_dirty!(input, edge)
    end
    input.output.dirty = false
    return
end
# (a) ComputePipeline/src/ComputePipeline.jl:909 `setindex!(::Computed, value)` narrows its parent to `Input` (the
# UnionAll), so a Block attribute's assignment (`slider.value[] = v`, `button.clicks[] += 1`) runs the untyped
# `_setindex!(::Input, ...)`, not StaticDispatch's methods of `Input{ComputeGraph}`. Narrowed to that; a node
# computed by an edge is not assigned at run time in this program.
@noinline assigned_computed() = error("ComputePipeline: assigning a computed node (not an input) is not supported in this build")
Base.Experimental.@overlay WASM function Base.setindex!(computed::CP.Computed, @nospecialize(value))
    parent = computed.parent
    parent isa CP.Input{CP.ComputeGraph} || (parent isa CP.Input ? unexpected_input() : assigned_computed())
    return CP._setindex!(parent::CP.Input{CP.ComputeGraph}, value)
end
# (a) ComputePipeline.jl:1365 `set_result_narrowed!`: a callback inferred to return `Any` gives a result of type
# `Tuple` (abstract), whose `set_result!` is ComputePipeline's untyped one. Stored by the edge's output types instead.
@generated function set_result_by_outputs!(edge::CP.TypedEdge{IT, OT}, result::Tuple) where {IT, OT}
    N = fieldcount(OT)
    calls = [:(set_one!(edge, $k, getfield(edge.outputs, $k), getfield(result, $k))) for k in 1:N]
    return quote
        length(result) == $N || wrong_result_type()
        $(calls...)
        return
    end
end
Base.Experimental.@overlay WASM function CP.set_result_narrowed!(edge::CP.TypedEdge, result)
    if result isa Tuple
        set_result_by_outputs!(edge, result)
    elseif result isa Nothing
        CP.set_result!(edge, nothing)
    elseif result isa CP.SkipUpdate
        CP.set_result!(edge, CP.skip_update)
    else
        wrong_result_type()
    end
    return
end
# (a) Makie/src/utilities/texture_atlas.jl:444 a marker given as a type (`marker = Circle`, the Slider's knob) is a
# `UnionAll` value: `marker_to_sdf_shape(marker)` is a dynamic call. The two shape types, told apart by `<:`.
Base.Experimental.@overlay WASM function Makie.marker_to_sdf_shape(x::UnionAll)
    x <: Makie.Circle && return Makie.CIRCLE
    x <: Makie.Rect && return Makie.RECTANGLE
    return error("not a valid scatter marker shape type")
end
end
