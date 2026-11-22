# Text without FreeType at run time: a texture atlas prerendered at build time and a table of the font metrics
# recorded natively for a closed set of characters. Class (b): build-time override. Wasm only (overlays), so the
# native reference keeps FreeType. A character outside the recorded set is an error at run time, not a FreeType call.
module TextOverrides
using WasmCodegen, Makie
import FreeTypeAbstraction as FTA
const WASM = WasmCodegen.Runtime.WASM_METHODS

struct FontInfo
    height::Int16
    units_per_EM::UInt16
    ascender::Int16
    descender::Int16
    family_name::String
    chars::Dict{Char, UInt64}   # char => glyph index
end
const FONTS = IdDict{FTA.FTFont, FontInfo}()
const ATLAS = Ref{Makie.TextureAtlas}()
const FONTS_BY_NAME = Dict{Symbol, FTA.FTFont}()   # (the theme's `fonts`, resolved at build time)

"Natively, at build time: record `fonts`' metrics for `chars`, fill their extent caches and render them into the atlas."
function prepare!(chars; fonts = [Makie.to_font("TeX Gyre Heros Makie")])
    fs = Makie.current_default_theme().fonts
    for k in keys(fs)
        FONTS_BY_NAME[k] = Makie.to_font(fs, k)
    end
    atlas = Makie.get_texture_atlas()
    ATLAS[] = atlas
    for f in fonts
        d = Dict{Char, UInt64}()
        for c in chars
            gi = FTA.glyph_index(f, c)
            gi == 0 && continue
            d[c] = gi
            FTA.get_extent(f, gi)                  # (fills f.extent_cache)
            Makie.glyph_uv_width!(atlas, gi, f)    # (renders the SDF into the atlas, as the Glyphs plot does)
        end
        FONTS[f] = FontInfo(f.height, f.units_per_EM, f.ascender, f.descender, f.family_name, d)
    end
    return
end

@noinline not_recorded(c) = error(string("text: character not in the build-time glyph set: ", c))
@noinline not_in_atlas() = error("text: glyph not in the prerendered texture atlas")
info(font::FTA.FTFont) = FONTS[font]

# (FreeTypeAbstraction/src/types.jl:233) `FT_Get_Char_Index`
Base.Experimental.@overlay WASM FTA.glyph_index(face::FTA.FTFont, c::Char) = get(info(face).chars, c, UInt64(0))
# (types.jl:176) C fields of the `FT_FaceRec` by `unsafe_load`: the recorded ones; Julia fields as they are
Base.Experimental.@overlay WASM function Base.getproperty(font::FTA.FTFont, s::Symbol)
    s === :height && return info(font).height
    s === :units_per_EM && return info(font).units_per_EM
    s === :ascender && return info(font).ascender
    s === :descender && return info(font).descender
    s === :family_name && return info(font).family_name
    return getfield(font, s)
end
# (types.jl:219) the extent cache only; a miss would be `FT_Load_Glyph`
Base.Experimental.@overlay WASM function FTA.get_extent(face::FTA.FTFont, glyphspec)
    gi = FTA.glyph_index(face, glyphspec)
    ext = get(FTA.get_cache(face), gi, nothing)
    ext === nothing && not_recorded(glyphspec)
    return ext
end
# (Makie/src/utilities/texture_atlas.jl:239) no fallback fonts (finding them is FreeType)
Base.Experimental.@overlay WASM function Makie.find_font_for_char(glyph::Char, font::Makie.NativeFont)
    haskey(info(font).chars, glyph) || glyph in ('\n', '\r', '\t') || not_recorded(glyph)
    return font
end
# (a glyph index is already a glyph of `font`: no fallback fonts, whose loading is FreeType and mmap)
Base.Experimental.@overlay WASM Makie.find_font_for_char(glyph::Integer, font::Makie.NativeFont) = font
# (Makie/src/conversions.jl:1635) a font of the `fonts` collection by name: `to_value` of untyped attributes
Base.Experimental.@overlay WASM function Makie.to_font(fonts::Makie.Attributes, s::Symbol)
    f = get(FONTS_BY_NAME, s, nothing)
    f === nothing && error(string("text: font ", s, " not in the build-time fonts"))
    return f
end
# (texture_atlas.jl:139) the prerendered atlas, not a cache that loads or renders one
Base.Experimental.@overlay WASM Makie.get_texture_atlas(resolution::Int, pix_per_glyph::Int) = ATLAS[]
# (texture_atlas.jl:288) a lookup, not a render (FreeType or BezierPath)
Base.Experimental.@overlay WASM function Makie.insert_glyph!(atlas::Makie.TextureAtlas, hash::UInt32,
        path_or_glyp::Union{Makie.BezierPath, Tuple{UInt64, Makie.NativeFont}})
    idx = get(atlas.mapping, hash, 0)
    idx == 0 && not_in_atlas()
    return idx
end

# (a)/(b) WGLMakie/src/plot-primitives.jl:443 `glyph_data` is a `Dict{Symbol, Any}`, which ComputePipeline compares with
# `isequal` over `Any` values (ComputePipeline.jl:1199). Compared with the value types it has (`:glyph_hashes`,
# `Vector{UInt32}`; `:scales`, `Vector{Float32}`), as natively: the update is sent only when it changed.
glyph_value_same(a, b) =
    a isa Vector{UInt32} && b isa Vector{UInt32} ? isequal(a::Vector{UInt32}, b::Vector{UInt32}) :
    a isa Vector{Float32} && b isa Vector{Float32} ? isequal(a::Vector{Float32}, b::Vector{Float32}) : false
Base.Experimental.@overlay WASM function Makie.ComputePipeline.is_same(old::Dict{Symbol, Any}, new::Dict{Symbol, Any})
    length(old) == length(new) || return false
    for (k, v) in new
        haskey(old, k) || return false
        glyph_value_same(old[k], v) || return false
    end
    return true
end

@noinline no_specs() = error("text: layout specs (LaTeX rules, text_handler plots) are not supported in this build")
"""
(b) Text without layout specs: Makie/src/basic_recipes/text.jl:742 places each spec of the plotlist child (`PlotSpec`
with `Dict{Symbol,Any}` keywords, `symbol_to_plot`): that is creating plots at run time, compiled even when the
specs are empty (plain strings and `rich` text have none). Called at build time with the program's text plots.
"""
function no_text_specs!(plots...)
    for p in plots
        F = typeof(p.attributes[:_placed_text_specs].parent.callback.user_func)
        @eval Base.Experimental.@overlay WASM (f::$F)(specs::Vector{Makie.PlotSpec}, rest...) =
            isempty(specs) ? Makie.PlotSpec[] : no_specs()
    end
    return
end
# (the plotlist child's `converted` observable is synced with a `deepcopy` of its `Vector{PlotSpec}`,
# ComputePipeline.jl:683: always empty here)
Base.Experimental.@overlay WASM function Makie.ComputePipeline.sync_observable_value!(
        obs::Makie.Observable, val::Tuple{Vector{Makie.PlotSpec}}, use_deepcopy::Bool)
    old = obs.val
    (isempty(val[1]) && old isa Tuple{Vector{Makie.PlotSpec}} && isempty(old[1])) || no_specs()
    return false
end

# (a) Makie/src/basic_recipes/text.jl:74-79 the text argument callback tests `args isa Tuple{<:Union{AbstractString,
# RichText}}` etc.: these `Tuple{<:...}` types are built at run time (`Core._typevar`, which WasmCodegen cannot
# compile: class (c)). The same tests as methods, whose signatures are built when they are defined:
const StrLike = Union{AbstractString, Makie.RichText}
is_str(::Tuple{<:StrLike}) = true
is_str(@nospecialize(x)) = false
is_strvec(::Tuple{<:AbstractVector{<:StrLike}}) = true
is_strvec(@nospecialize(x)) = false
is_pairvec(::Tuple{<:AbstractVector{<:Tuple{<:Any, <:Makie.VecTypes}}}) = true
is_pairvec(@nospecialize(x)) = false
function text_args(inputs, changed)
    a_pos, a_text, args... = values(inputs)
    _, text_changed, args_changed... = values(changed)
    if is_str(args)
        return ((a_pos,), Makie.text_update([args[1]], args_changed[1]))
    elseif is_strvec(args)
        return ((a_pos,), Makie.text_update(args[1], args_changed[1]))
    elseif is_pairvec(args)
        return ((last.(args[1]),), Makie.text_update(first.(args[1]), args_changed[1]))
    else
        return (args, Makie.text_update(Makie.to_string_arr(a_text), text_changed))
    end
end
"Called at build time with the program's text plots."
function typed_text_args!(plots...)
    for p in plots
        cb = p.attributes[:_positions].parent.callback
        F = typeof(cb)
        @eval Base.Experimental.@overlay WASM (f::$F)(inputs, changed, cached) = text_args(inputs, changed)
    end
    return
end
end
