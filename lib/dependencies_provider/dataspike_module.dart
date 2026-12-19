import 'package:dataspikemobilesdk/analytics/analytics_transport.dart';
import 'package:dataspikemobilesdk/data/api/dataspike_http_client.dart';
import 'package:dataspikemobilesdk/main/models/dataspike_dependencies.dart';
import 'package:dataspikemobilesdk/data/api/dataspike_api_service.dart';
import 'package:dataspikemobilesdk/data/repository/dataspike_repository.dart';
import 'package:dataspikemobilesdk/domain/managers/dataspike_verification_manager.dart';
import 'package:dataspikemobilesdk/domain/mappers/verification_response_mapper.dart';
import 'package:dataspikemobilesdk/domain/mappers/upload_image_response_mapper.dart';
import 'package:dataspikemobilesdk/domain/mappers/countries_response_mapper.dart';
import 'package:dataspikemobilesdk/domain/mappers/empty_response_mapper.dart';
import 'package:dataspikemobilesdk/domain/mappers/proceed_with_verification_response_mapper.dart';
import 'package:dataspikemobilesdk/domain/mappers/upload_manual_file_response_mapper.dart';
import 'package:dataspikemobilesdk/domain/mappers/message_response_mapper.dart';
import 'package:dataspikemobilesdk/domain/managers/dataspike_personal_data_fields_manager.dart';
import 'package:dataspikemobilesdk/domain/managers/permission_service.dart';

abstract class DataspikeModule {
  IDataspikeRepository get dataspikeRepository;
  VerificationManager get verificationManager;
  PersonalDataManager get personalDataManager;
  PermissionService get permissionService;
  AnalyticsTransport get analyticsTransport;
  String get shortId;
  bool get showMlScores;
  bool get livenessOnly;
  bool get livenessDryRun;
  bool get showCapturedFrameScores;
  bool get showDocumentMlScores;
  bool get showDocumentFrameScores;
  bool get documentOnly;
  bool get documentDryRun;
}

class DataspikeModuleImpl implements DataspikeModule {
  final DataspikeDependencies dependencies;
  late final IDataspikeRepository _dataspikeRepository;
  late final VerificationManager _verificationManager;
  late final PersonalDataManager _personalDataManager;
  late final PermissionService _permissionService;
  late final AnalyticsTransport _analyticsTransport;

  DataspikeModuleImpl(this.dependencies) {
    final baseUrl = dependencies.isDebug
        ? 'https://sandboxapi.dataspike.io/'
        : 'https://api.dataspike.io/';
    final apiService = DataspikeApiServiceImpl(
      baseUrl: baseUrl,
      apiToken: dependencies.dsApiToken,
    );
    _dataspikeRepository = DataspikeRepositoryImpl(
      apiService: apiService,
      shortId: dependencies.shortId,
      verificationResponseMapper: VerificationResponseMapper(),
      uploadImageResponseMapper: UploadImageResponseMapper(),
      uploadManualFileResponseMapper: UploadManualFileResponseMapper(),
      countriesResponseMapper: CountriesResponseMapper(),
      emptyResponseMapper: EmptyResponseMapper(),
      proceedWithVerificationResponseMapper: ProceedWithVerificationResponseMapper(),
      messageResponseMapper: MessageResponseMapper(),
    );
    _analyticsTransport = HttpAnalyticsTransport(
      baseUrl: baseUrl,
      apiToken: dependencies.dsApiToken,
      shortId: dependencies.shortId,
      client: DataspikeHttpClient(),
    );
    _verificationManager = VerificationManager();
    _personalDataManager = PersonalDataManager();
    _permissionService = PermissionService();
    _permissionService.requestCameraStatus();
  }

  @override
  String get shortId => dependencies.shortId;

  @override
  bool get showMlScores => dependencies.showMlScores;

  @override
  bool get livenessOnly => dependencies.livenessOnly;

  @override
  bool get livenessDryRun => dependencies.livenessDryRun;

  @override
  bool get showCapturedFrameScores => dependencies.showCapturedFrameScores;

  @override
  bool get showDocumentMlScores => dependencies.showDocumentMlScores;

  @override
  bool get showDocumentFrameScores => dependencies.showDocumentFrameScores;

  @override
  bool get documentOnly => dependencies.documentOnly;

  @override
  bool get documentDryRun => dependencies.documentDryRun;

  @override
  IDataspikeRepository get dataspikeRepository => _dataspikeRepository;

  @override
  VerificationManager get verificationManager => _verificationManager;

  @override
  PersonalDataManager get personalDataManager => _personalDataManager;

  @override
  PermissionService get permissionService => _permissionService;

  @override
  AnalyticsTransport get analyticsTransport => _analyticsTransport;
}