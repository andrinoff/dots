-- Rosé Pine Sketch: rose pen on dusk paper.
local active_border = { colors = { "rgb(ebbcba)", "rgb(c4a7e7)" }, angle = 45 }
local inactive_border = "rgb(26233a)"

hl.config({
  general = {
    col = {
      active_border = active_border,
      inactive_border = inactive_border,
    },
  },

  group = {
    col = {
      border_active = active_border,
      border_inactive = inactive_border,
    },

    groupbar = {
      font_family = "MonoLisa",
      font_weight_active = "bold",
      text_color = "rgb(e0def4)",
      text_color_inactive = "rgba(e0def466)",
      col = {
        active = "rgba(ebbcba1a)",
        inactive = "rgba(00000000)",
      },
    },
  },
})
