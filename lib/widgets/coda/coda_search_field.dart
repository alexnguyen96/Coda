import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/theme/coda_theme.dart';
import 'package:mornye/theme/corners.dart';
import 'package:mornye/theme/mornye_theme.dart';
import 'package:mornye/widgets/coda/field_reach.dart';

/// iOS 9's search field: a flat gray box with small corners, a magnifier
/// before the words and a round cross after them. All of the box takes a tap.
class CodaSearchField extends StatelessWidget {
  const CodaSearchField({
    super.key,
    required this.controller,
    required this.hintText,
    required this.clearTooltip,
    required this.onClear,
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.autofocus = false,
    this.leading,
    this.trailing,
  });

  final TextEditingController controller;
  final String hintText;
  final String clearTooltip;

  /// Called once the cross has emptied the field.
  final VoidCallback onClear;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final FocusNode? focusNode;
  final bool autofocus;

  /// Replaces the magnifier. A picture without a tap of its own needs an
  /// [IgnorePointer], as [FieldReach] tells.
  final Widget? leading;

  /// Stands at the end while the field is empty, or always when the page
  /// clears the field by itself.
  final Widget? trailing;

  static double heightOf(BuildContext context) =>
      math.max(34, MediaQuery.textScalerOf(context).scale(16) * 1.25 + 14);

  static Color fill(BuildContext context) {
    if (context.isPaper) return Colors.white;
    return Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff2c2c2e)
        : const Color(0xffe3e4e6);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final height = heightOf(context);
    final style = theme.textTheme.bodyLarge!.copyWith(
      fontSize: 16,
      height: 1.25,
      letterSpacing: -0.2,
      color: scheme.onSurface,
    );
    // The cross and the magnifier are part of the field: a tap on them keeps
    // the keyboard.
    return TextFieldTapRegion(
      child: Semantics(
        container: true,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            color: fill(context),
            borderRadius: BorderRadius.circular(Corners.control),
            border: context.isPaper
                ? Border.all(color: CodaTheme.paperInk)
                : null,
          ),
          child: FieldReach(
            child: Row(
              children: [
                leading ??
                    IgnorePointer(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: 8,
                          end: 7,
                        ),
                        child: Icon(
                          CupertinoIcons.search,
                          size: 17,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    autofocus: autofocus,
                    textInputAction: TextInputAction.search,
                    keyboardType: TextInputType.text,
                    textCapitalization: TextCapitalization.none,
                    style: style,
                    cursorColor: scheme.primary,
                    cursorWidth: context.isPaper ? 2 : 2,
                    maxLines: 1,
                    inputFormatters: [
                      FilteringTextInputFormatter.singleLineFormatter,
                    ],
                    decoration: InputDecoration.collapsed(
                      hintText: hintText,
                      hintStyle: style.copyWith(
                        color: scheme.onSurfaceVariant,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    onChanged: onChanged,
                    onSubmitted: onSubmitted,
                    onTapOutside: (_) =>
                        (focusNode ?? FocusManager.instance.primaryFocus)
                            ?.unfocus(),
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: controller,
                  builder: (context, value, _) => value.text.isEmpty
                      ? trailing ?? const SizedBox(width: 8)
                      : IconButton(
                          tooltip: clearTooltip,
                          padding: EdgeInsets.zero,
                          constraints: BoxConstraints.tightFor(
                            width: 36,
                            height: height,
                          ),
                          iconSize: 17,
                          color: scheme.onSurfaceVariant,
                          icon: const Icon(CupertinoIcons.clear_circled_solid),
                          onPressed: () {
                            controller.clear();
                            onClear();
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
