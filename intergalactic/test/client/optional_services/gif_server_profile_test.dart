import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_v2.dart';
import 'package:intergalactic/config/gif_client_configuration.dart';

void main() {
  List<int> fixture(String name) => File(
    'test/client/optional_services/fixtures/gif_server/$name.json',
  ).readAsBytesSync();

  test(
    'exact SERVER public direct-client fixtures accept both provider tuples',
    () {
      for (final provider in ['klipy', 'giphy']) {
        final configuration = GifClientConfiguration.parse(
          fixture(provider),
          serverName: 'example.org:8448',
          platform: 'windows',
          channel: 'debug',
        );
        expect(configuration.provider, provider);
        expect(configuration.serverName, 'example.org:8448');
        expect(
          configuration.toString(),
          isNot(contains(configuration.credential)),
        );
      }
    },
  );

  test(
    'exact SERVER relay pages preserve original-provider Matrix provenance',
    () {
      final wrapper = jsonDecode(utf8.decode(fixture('manifest'))) as Map;
      final capability = wrapper['manifest']['capabilities']['gif'] as Map;
      for (final delivery in ['direct-provider', 'same-origin-relay']) {
        final policy = OptionalGifV2Policy.fromCapability(
          searchEndpoint: Uri.parse(capability['endpoint'] as String),
          attribution: capability['attribution'],
          mediaDelivery: delivery,
          reporting: capability['reporting'],
        );
        final page = decodeOptionalGifV2Page(
          fixture(delivery == 'direct-provider' ? 'page-direct' : 'page-media'),
          request: OptionalGifV2SearchRequest(query: 'original search'),
          attribution: policy.attribution,
          mediaDelivery: policy.mediaDelivery,
          relayEndpoint: policy.endpoint,
        );
        expect(page.items, hasLength(1));
        final item = page.items.single;
        expect(item.message.mediaUrl, startsWith('https://static.klipy.com/'));
        expect(
          jsonEncode(item.message.toContent()),
          isNot(contains('relay.example.org')),
        );
        expect(
          item.mediaUrl.host,
          delivery == 'same-origin-relay'
              ? 'relay.example.org'
              : 'static.klipy.com',
        );
        expect(policy.reportEndpoint.origin, policy.endpoint.origin);
      }
    },
  );
}
