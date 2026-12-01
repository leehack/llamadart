// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../app/studio_tensor_npu_host.dart';

/// Opens the license and attribution included with the installed dispatch.
Future<void> showStudioTensorNpuNotices(BuildContext context) {
  final notices = readTensorNpuNotices();
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Google Tensor dispatch 2.4.1'),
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
                return const Center(
                  child: Text(
                    'Google Tensor dispatch notices are unavailable.',
                  ),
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
