import 'package:llamadart/llamadart.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';

Future<void> main(List<String> args) async {
  final store = await ModelStore.open(directory: args[0], appId: args[1]);
  await store.ensure(
    LlamaModel(
      ModelSource.url(Uri.parse(args[2])),
      projector: args.length == 4 ? ModelSource.url(Uri.parse(args[3])) : null,
    ),
    options: ModelLoadOptions(maxRetries: 0),
  );
}
