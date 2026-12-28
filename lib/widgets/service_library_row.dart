import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/controllers/clickable_metadata.dart';
import 'package:mornye/models/service_library.dart';
import 'package:mornye/providers/service_library_provider.dart';
import 'package:mornye/screens/service_library_screen.dart';
import 'package:mornye/widgets/account_logo.dart';
import 'package:mornye/widgets/mornye_library_sections.dart';
import 'package:mornye/widgets/service_library_settings.dart';

/// Opens what a person keeps at [service] from the Library's overview. Takes
/// no room until they are signed in there.
class ServiceLibraryRow extends ConsumerStatefulWidget {
  const ServiceLibraryRow({
    super.key,
    required this.service,
    required this.edit,
    required this.editing,
  });

  final LibraryService service;
  final Animation<double> edit;
  final bool editing;

  @override
  ConsumerState<ServiceLibraryRow> createState() => _ServiceLibraryRowState();
}

class _ServiceLibraryRowState extends ConsumerState<ServiceLibraryRow> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(serviceLibraryProvider(widget.service).notifier).refresh(),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    if (!ref.watch(
      serviceLibraryProvider(service).select((s) => s.connected),
    )) {
      return const SizedBox.shrink();
    }
    return MornyeLibrarySectionRow(
      index: 0,
      icon: Icons.library_music_outlined,
      leading: AccountLogoTile(serviceLogo(service)),
      label: service.label,
      edit: widget.edit,
      editing: widget.editing,
      editable: false,
      onOpen: () => unawaited(
        pushPage<void>(context, (_) => ServiceLibraryScreen(service: service)),
      ),
    );
  }
}
