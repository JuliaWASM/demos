# Makie's Slider and Button with typed reads, for Wasm (class (a): the same change would be an upstream PR).
#
# A Block's attributes are `ComputePipeline.Computed` nodes, whose `[]` is inferred as `Any`. The Slider's and
# Button's mouse handlers read them (`sliderrange[]`, `sl.value[]`, `b.clicks[]`, colors) and pass the values on,
# so every call after such a read is a dynamic call, which a trimmed program can't compile. Below, the same
# handlers with each read asserted to the type it has in this program (recorded natively when the figure is
# built), as overlays of the closures' call methods and of the helper functions they call: Wasm only, so the
# native reference runs Makie's own code.
#
# The Button's colors are a `map!` over `(mousestate, out, active, hover)`, whose callback `to_color`s an untyped
# read of the chosen attribute: WasmCompat's closed world calls it with every combination of the value types of
# untyped observables (2000 call signatures in the first build). Its colors are fixed at build time here: the
# `map!` is replaced natively by a typed listener of `mousestate` (`ButtonColors`).
module TypedBlocks
using Makie, Observables, WasmCodegen
using Makie: Slider, Button, MouseEvent, Consume, closest_fractionindex, RGBAf
const WASM = WasmCodegen.Runtime.WASM_METHODS

# the closure type defined at `file:line` of Makie (the method of a `do` block)
function closure_at(file::AbstractString, line::Int)
    for n in names(Makie; all = true)
        s = string(n)
        startswith(s, "#") || continue
        isdefined(Makie, n) || continue
        T = getfield(Makie, n)
        T isa Union{DataType, UnionAll} || continue
        ms = Base._methods_by_ftype(Tuple{T, Vararg{Any}}, -1, Base.get_world_counter())
        ms isa Vector || continue
        any(m -> basename(string(m.method.file)) == file && m.method.line == line, ms) && return T
    end
    error("no closure at $file:$line")
end

struct ButtonColors{O <: Observable}
    result::O
    colors::NTuple{3, RGBAf}   # out, active, hover
end
function (c::ButtonColors)(s::Symbol)
    c.result[] = s === :out ? c.colors[1] : s === :active ? c.colors[2] : c.colors[3]
    return
end

"Natively, after the figure is built: the Button's color maps replaced by typed listeners."
function fix_button_colors!(bt::Button)
    # mousestate: captured by the Button's mouse handlers (listeners of its MouseEventHandle's observable)
    ev = events(bt.blockscene)
    states = Set{Observable{Symbol}}()
    for (_, l) in Observables.listeners(ev.mouseposition)
        hasfield(typeof(l), :scene) && getfield(l, :scene) === bt.blockscene || continue
        for (_, h) in Observables.listeners(getfield(l, :mouseevent))
            # (each handler is wrapped by `onmouseover` & co: its closure is a field of the wrapper)
            for g in (h, (getfield(h, i) for i in 1:nfields(h))...)
                hasfield(typeof(g), :mousestate) && push!(states, getfield(g, :mousestate))
            end
        end
    end
    length(states) == 1 || error("Button: expected one mousestate observable, found $(length(states))")
    mousestate = only(states)
    n = 0
    for (_, mc) in copy(Observables.listeners(mousestate))
        mc isa Observables.MapCallback || continue
        f = mc.f
        attrs = hasfield(typeof(f), :bcolors) ? f.bcolors : f.lcolors
        colors = map(a -> Makie.to_color(a[])::RGBAf, (attrs.out, attrs.active, attrs.hover))
        for o in mc.args
            off(o, mc)
        end
        on(ButtonColors(mc.result, colors), mousestate)
        n += 1
    end
    n == 2 || error("Button: expected two color maps, found $n")
    return
end

"Natively: define the overlays, with the types the Sliders' attributes have in this program."
function install!(sl::Slider)
    RT = typeof(sl.range[])
    VT = typeof(sl.value[])
    CT = typeof(sl.color_active_dimmed[])
    CI = typeof(sl.color_inactive[])
    F59 = closure_at("slider.jl", 67)    # onany(selected_index, dragging)
    F67 = closure_at("slider.jl", 111)   # onmouseleftdrag
    F69 = closure_at("slider.jl", 135)   # onmouseleftdragstop
    F71 = closure_at("slider.jl", 143)   # onmouseleftdown
    F73 = closure_at("slider.jl", 152)   # onmouseleftdoubleclick
    F77 = closure_at("slider.jl", 162)   # onmouseout
    @eval begin
        Base.Experimental.@overlay WASM function Makie.closest_index(sliderrange, value)
            rng = sliderrange::$RT
            value = value::$VT
            for (i, val) in enumerate(rng)
                if val == value
                    return i
                end
            end
            return Makie.closest_index_inexact(rng, value)
        end
        Base.Experimental.@overlay WASM function Makie.closest_index_inexact(sliderrange, value::Number)
            rng = sliderrange::$RT
            value = value::$VT
            _, selected_i = findmin(val -> abs(val - value), rng)
            return selected_i
        end
        Base.Experimental.@overlay WASM function Makie.closest_fractionindex(sliderrange, fraction)
            n = length(sliderrange::$RT)
            onestepfrac = 1 / (n - 1)
            i = round(Int, fraction / onestepfrac) + 1
            return min(max(i, 1), n)
        end
        Base.Experimental.@overlay WASM function Makie.set_close_to!(slider::Slider, value)
            rng = slider.range[]::$RT
            closest = Makie.closest_index(rng, value)
            slider.selected_index = closest
            return rng[closest]
        end
        Base.Experimental.@overlay WASM function (f::$F59)(i::Int, dragging::Bool)
            sl = f.sl
            new_val = get(f.sliderrange[]::$RT, i, nothing)
            has_value = !isnothing(new_val)
            has_changed = (sl.value[]::$VT) != new_val
            drag_updates = (sl.update_while_dragging[]::Bool) || !dragging
            if has_value && has_changed && drag_updates
                sl.value[] = new_val
            end
            return
        end
        Base.Experimental.@overlay WASM function (f::$F67)(event::MouseEvent)
            sl = f.sl
            endpoints = f.endpoints
            rng = f.sliderrange[]::$RT
            f.dragging[] = true
            fraction = clamp(
                if sl.horizontal[]::Bool
                    (event.px[1] - endpoints[][1][1]) / (endpoints[][2][1] - endpoints[][1][1])
                else
                    (event.px[2] - endpoints[][1][2]) / (endpoints[][2][2] - endpoints[][1][2])
                end, 0, 1
            )
            newindex = closest_fractionindex(rng, fraction)
            if sl.snap[]::Bool
                fraction = (newindex - 1) / (length(rng) - 1)
            end
            f.displayed_sliderfraction[] = fraction
            if f.selected_index[] != newindex
                f.selected_index[] = newindex
            end
            return Consume(true)
        end
        Base.Experimental.@overlay WASM function (f::$F69)(event::MouseEvent)
            sl = f.sl
            f.dragging[] = false
            f.sliderfraction[] = f.sliderfraction[]
            f.linecolors[] = [sl.color_active_dimmed[]::$CT, sl.color_inactive[]::$CI]
            return Consume(true)
        end
        Base.Experimental.@overlay WASM function (f::$F71)(event::MouseEvent)
            sl = f.sl
            endpoints = f.endpoints
            pos = event.px
            dim = (sl.horizontal[]::Bool) ? 1 : 2
            frac = (pos[dim] - endpoints[][1][dim]) / (endpoints[][2][dim] - endpoints[][1][dim])
            f.selected_index[] = closest_fractionindex(f.sliderrange[]::$RT, frac)
            return Consume(true)
        end
        Base.Experimental.@overlay WASM function (f::$F73)(event::MouseEvent)
            sl = f.sl
            rng = f.sliderrange[]::$RT
            sv = sl.startvalue[]
            f.selected_index[] = Makie.closest_index(rng, sv === Makie.automatic ? zero(eltype(rng)) : sv::$VT)
            return Consume(true)
        end
        Base.Experimental.@overlay WASM function (f::$F77)(event::MouseEvent)
            sl = f.sl
            f.button_magnification[] = 1.0
            f.linecolors[] = [sl.color_active_dimmed[]::$CT, sl.color_inactive[]::$CI]
            return Consume(false)
        end
    end
    return
end

"Natively: the Button's click counter, typed."
function install!(bt::Button)
    F145 = closure_at("button.jl", 76)   # onmouseleftclick
    @eval Base.Experimental.@overlay WASM function (f::$F145)(event::MouseEvent)
        b = f.b
        b.clicks[] = (b.clicks[]::Int) + 1
        return Consume(true)
    end
    fix_button_colors!(bt)
    return
end
end
