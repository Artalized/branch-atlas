// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'protocol.dart';

/// The hosts a plaintext `ws://` endpoint may name. A loopback address never
/// leaves the machine, so cleartext framing there is not exposed traffic; every
/// other host is remote and stays TLS-only in every build.
const Set<String> kLoopbackHosts = {'127.0.0.1', '::1', 'localhost'};

/// Whether [host] names the local machine.
bool isLoopbackHost(String host) {
  // Uri.host strips the brackets from an IPv6 literal, but a raw host string
  // taken from configuration may still carry them.
  final normalized = host.toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
  return kLoopbackHosts.contains(normalized);
}

/// Whether [endpoint] is an endpoint this client is allowed to open.
///
/// `wss://` is always allowed. `ws://` is allowed only against a loopback host,
/// which is what the local development server (`tool/verify-real-server.sh`)
/// serves; a remote cleartext endpoint is refused in every build, so no release
/// configuration can silently downgrade the transport.
bool isAllowedEndpoint(Uri endpoint) {
  if (endpoint.scheme == 'wss') {
    return true;
  }
  return endpoint.scheme == 'ws' && isLoopbackHost(endpoint.host);
}

/// Why [address], as a user typed it, cannot be used, or null when it can. The
/// text does not repeat the address, which may hold a pasted secret.
String? endpointProblem(String address) {
  if (address.isEmpty) {
    return 'Enter the address of the server.';
  }
  final endpoint = Uri.tryParse(address);
  if (endpoint == null || endpoint.host.isEmpty) {
    return 'Enter a full address, such as wss://atlas.example.com/ws.';
  }
  if (endpoint.userInfo.isNotEmpty || endpoint.hasQuery || endpoint.hasFragment) {
    return 'The address must not contain a user name, a password, “?” or “#”.';
  }
  if (!isAllowedEndpoint(endpoint)) {
    return 'The address must start with wss://, so that the connection is '
        'encrypted. ws:// works only for a server on this device.';
  }
  return null;
}

/// Throw unless [endpoint] satisfies [isAllowedEndpoint].
///
/// [source] names the layer reporting the refusal so a configuration error and
/// a connect-time refusal read differently in a log.
void checkEndpointAllowed(Uri endpoint, {required String source}) {
  if (isAllowedEndpoint(endpoint)) {
    return;
  }
  throw ArtalizedTransportException(
    '$source: refusing non-TLS endpoint "$endpoint"; wss:// is required for '
    'any host other than loopback (${kLoopbackHosts.join(', ')})',
  );
}
