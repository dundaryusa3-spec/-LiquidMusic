package com.music.laya.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.music.laya.data.settings.SosyPalette

// Apple Music's signature red. No longer the primary accent, but kept for the
// spots (Replay's rank badge) that want that specific red regardless of theme.
val AccentRed = Color(0xFFFA2D48)

private val DarkColors = darkColorScheme(
    primary = Color.White,
    onPrimary = Color.Black,
    background = Color.Black,
    onBackground = Color.White,
    surface = Color(0xFF0D0D0F),
    onSurface = Color.White,
    surfaceVariant = Color(0xFF1C1C1E),
    onSurfaceVariant = Color(0xFF8E8E93),
    outline = Color(0xFF2C2C2E),
)

private val LightColors = lightColorScheme(
    primary = Color.Black,
    onPrimary = Color.White,
    background = Color.White,
    onBackground = Color.Black,
    surface = Color(0xFFF7F7F9),
    onSurface = Color.Black,
    surfaceVariant = Color(0xFFF2F2F7),
    onSurfaceVariant = Color(0xFF6E6E73),
    outline = Color(0xFFE5E5EA),
)

private data class PaletteColors(val accent: Color, val background: Color, val surface: Color)

internal fun sosyColorScheme(palette: SosyPalette, dark: Boolean): ColorScheme {
    val base = if (dark) DarkColors else LightColors
    val colors = when (palette) {
        SosyPalette.CLASSIC -> return base
        SosyPalette.OCEAN -> if (dark) PaletteColors(Color(0xFF80DAEF), Color(0xFF061922), Color(0xFF102B37))
            else PaletteColors(Color(0xFF005B72), Color(0xFFF1FAFE), Color(0xFFE1F1F8))
        SosyPalette.FOREST -> if (dark) PaletteColors(Color(0xFFABE1B3), Color(0xFF0A1C13), Color(0xFF182D21))
            else PaletteColors(Color(0xFF28623B), Color(0xFFF4FAF2), Color(0xFFE4F0E2))
        SosyPalette.PLUM -> if (dark) PaletteColors(Color(0xFFF2B6E4), Color(0xFF211224), Color(0xFF322037))
            else PaletteColors(Color(0xFF81366F), Color(0xFFFFF5FD), Color(0xFFF5E7F4))
        SosyPalette.SAND -> if (dark) PaletteColors(Color(0xFFF8CD84), Color(0xFF23190D), Color(0xFF352819))
            else PaletteColors(Color(0xFF785016), Color(0xFFFFFAED), Color(0xFFF5EDD7))
        SosyPalette.ROSE -> if (dark) PaletteColors(Color(0xFFFFB3BC), Color(0xFF241218), Color(0xFF35232A))
            else PaletteColors(Color(0xFF9E354D), Color(0xFFFFF5F6), Color(0xFFF8E7E9))
        SosyPalette.SLATE -> if (dark) PaletteColors(Color(0xFFB4D5EB), Color(0xFF101820), Color(0xFF202C37))
            else PaletteColors(Color(0xFF365C76), Color(0xFFF3F8FC), Color(0xFFE6EEF5))
        SosyPalette.INDIGO -> if (dark) PaletteColors(Color(0xFFC6C4FF), Color(0xFF17152B), Color(0xFF272442))
            else PaletteColors(Color(0xFF4F48A5), Color(0xFFF8F6FF), Color(0xFFEDE9FB))
    }
    val variant = androidx.compose.ui.graphics.lerp(colors.surface, colors.accent, 0.07f)
    return base.copy(
        primary = colors.accent,
        secondary = colors.accent,
        onSecondary = base.onPrimary,
        background = colors.background,
        surface = colors.surface,
        surfaceVariant = variant,
        onSurfaceVariant = if (dark) Color(0xFFBFC2CC) else Color(0xFF525560),
        surfaceTint = colors.accent,
        surfaceContainerLowest = colors.background,
        surfaceContainerLow = colors.surface,
        surfaceContainer = colors.surface,
        surfaceContainerHigh = variant,
        surfaceContainerHighest = variant,
    )
}

/**
 * SF Pro Display, the face Apple Music itself is set in. Android installs the
 * bundled files in LayaApplication; iOS's default font already is SF.
 */
var SFProDisplay: FontFamily = FontFamily.Default

// Heavy, tight typography — the backbone of the Apple Music look.
private val LayaScale = Typography(
    displayLarge = TextStyle(fontWeight = FontWeight.W800, fontSize = 34.sp, letterSpacing = (-0.8).sp),
    headlineLarge = TextStyle(fontWeight = FontWeight.W800, fontSize = 30.sp, letterSpacing = (-0.7).sp),
    headlineMedium = TextStyle(fontWeight = FontWeight.W700, fontSize = 22.sp, letterSpacing = (-0.4).sp),
    titleLarge = TextStyle(fontWeight = FontWeight.W700, fontSize = 20.sp, letterSpacing = (-0.3).sp),
    titleMedium = TextStyle(fontWeight = FontWeight.W600, fontSize = 16.sp, letterSpacing = (-0.2).sp),
    bodyLarge = TextStyle(fontWeight = FontWeight.W400, fontSize = 16.sp),
    bodyMedium = TextStyle(fontWeight = FontWeight.W400, fontSize = 14.sp),
    labelMedium = TextStyle(fontWeight = FontWeight.W600, fontSize = 12.sp),
    labelSmall = TextStyle(fontWeight = FontWeight.W600, fontSize = 11.sp),
)
// FontFamily.Default resolves to the platform's default typeface, which is the
// one OEM font pickers (Samsung's FlipFont, etc.) replace.
private val SystemTypography = LayaScale.withFamily(FontFamily.Default)

/** Applies [family] to every style in the scale, so nothing is left on Roboto. */
private fun Typography.withFamily(family: FontFamily) = Typography(
    displayLarge = displayLarge.copy(fontFamily = family),
    displayMedium = displayMedium.copy(fontFamily = family),
    displaySmall = displaySmall.copy(fontFamily = family),
    headlineLarge = headlineLarge.copy(fontFamily = family),
    headlineMedium = headlineMedium.copy(fontFamily = family),
    headlineSmall = headlineSmall.copy(fontFamily = family),
    titleLarge = titleLarge.copy(fontFamily = family),
    titleMedium = titleMedium.copy(fontFamily = family),
    titleSmall = titleSmall.copy(fontFamily = family),
    bodyLarge = bodyLarge.copy(fontFamily = family),
    bodyMedium = bodyMedium.copy(fontFamily = family),
    bodySmall = bodySmall.copy(fontFamily = family),
    labelLarge = labelLarge.copy(fontFamily = family),
    labelMedium = labelMedium.copy(fontFamily = family),
    labelSmall = labelSmall.copy(fontFamily = family),
)

@Composable
fun LayaTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    systemFont: Boolean = false,
    palette: SosyPalette = SosyPalette.CLASSIC,
    content: @Composable () -> Unit,
) {
    MaterialTheme(
        colorScheme = remember(palette, darkTheme) { sosyColorScheme(palette, darkTheme) },
        typography = if (systemFont) SystemTypography else remember(SFProDisplay) { LayaScale.withFamily(SFProDisplay) },
        content = content,
    )
}
