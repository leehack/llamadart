// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:llamadart/llamadart.dart';

import '../app/studio_android_npu_host.dart';

/// Display name of the installed dispatch kit.
String androidNpuVendorLabel(LiteRtLmNpuVendor vendor) =>
    vendor == LiteRtLmNpuVendor.mediaTek ? 'MediaTek' : 'Google Tensor';

/// Opens the attribution included with the Hexagon sidecar.
Future<void> showStudioAndroidHexagonNotice(BuildContext context) {
  final notices = readAndroidHexagonNotices();
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (context) => Scaffold(
        appBar: AppBar(title: const Text('Hexagon notices')),
        body: FutureBuilder<List<String>>(
          future: notices,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final documents = snapshot.data;
            if (documents == null || documents.length != 1) {
              return const Center(
                child: Text('Hexagon notices are unavailable.'),
              );
            }
            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SelectableText(documents.single),
            );
          },
        ),
      ),
    ),
  );
}

/// Opens the license and attribution included with the installed dispatch.
Future<void> showStudioAndroidNpuNotices(
  BuildContext context,
  LiteRtLmNpuVendor vendor,
) {
  final label = androidNpuVendorLabel(vendor);
  final notices = readAndroidNpuNotices(vendor);
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: Text('$label dispatch 2.4.1'),
            bottom: const TabBar(
              tabs: [
                Tab(text: 'License'),
                Tab(text: 'Third-party notices'),
              ],
            ),
          ),
          body: FutureBuilder<List<String>>(
            future: notices,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final documents = snapshot.data;
              if (documents == null || documents.length != 2) {
                return Center(
                  child: Text('$label dispatch notices are unavailable.'),
                );
              }
              return TabBarView(
                children: [
                  for (final document in documents)
                    SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: SelectableText(document),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
