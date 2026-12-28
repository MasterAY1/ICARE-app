export 'http_adapter_config_stub.dart'
    if (dart.library.io) 'http_adapter_config_io.dart'
    if (dart.library.html) 'http_adapter_config_web.dart';
