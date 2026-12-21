import 'package:material_ui/material_ui.dart';

class AppThemeColors extends ThemeExtension<AppThemeColors> {
  const AppThemeColors({
    required this.catalogSearchMatch,
  });

  final Color catalogSearchMatch;

  @override
  AppThemeColors copyWith({
    Color? catalogSearchMatch,
  }) {
    return AppThemeColors(
      catalogSearchMatch: catalogSearchMatch ?? this.catalogSearchMatch,
    );
  }

  @override
  AppThemeColors lerp(
    covariant AppThemeColors? other,
    double t,
  ) {
    if (other == null) return this;

    return AppThemeColors(
      catalogSearchMatch: Color.lerp(
        catalogSearchMatch,
        other.catalogSearchMatch,
        t,
      )!,
    );
  }
}
