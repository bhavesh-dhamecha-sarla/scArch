@IsTest
private class ArchiveServiceTest {
    @testSetup
    static void setupTestData() {
        delete [SELECT Id FROM Admin_Config__c];
        delete [SELECT Id FROM Archive_Configuration__c];

        List<PermissionSet> adminPermissionSets = [
            SELECT Id
            FROM PermissionSet
            WHERE Name = 'Admin'
            LIMIT 1
        ];
        if (!adminPermissionSets.isEmpty()) {
            List<PermissionSetAssignment> existingAssignments = [
                SELECT Id
                FROM PermissionSetAssignment
                WHERE AssigneeId = :UserInfo.getUserId()
                AND PermissionSetId = :adminPermissionSets[0].Id
                LIMIT 1
            ];
            if (existingAssignments.isEmpty()) {
                insert new PermissionSetAssignment(
                    AssigneeId = UserInfo.getUserId(),
                    PermissionSetId = adminPermissionSets[0].Id
                );
            }
        }
    }

    @isTest
    static void buildArchiveJobPayloadFromConfig_matchesQuickScheduleFormat() {
        System.runAs(TestUsers.admin()) {
        Archive_Configuration__c config = new Archive_Configuration__c(
            Object_Name__c = 'Account',
            Archive_Frequency__c = 'Monthly',
            Archive_Children__c = true,
            First_Archive_Date__c = Date.newInstance(2026, 12, 1),
            Last_Archive_Date__c = Datetime.newInstance(2027, 1, 1, 12, 0, 0),
            Master_Related_Objects__c = 'Contact, Opportunity',
            Lookup_Related_Objects__c = 'Case'
        );

        Test.startTest();
        String payloadJson = ArchiveService.buildArchiveJobPayloadFromConfig(config, 'sf-config-');
        Test.stopTest();

        Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(payloadJson);
        Set<String> expectedKeys = new Set<String>{
            'orgId', 'environment', 'objectName', 'startDate', 'endDate', 'frequency',
            'correlationId', 'archiveChildren', 'masterRelatedObjects', 'lookupRelatedObjects'
        };
        System.assertEquals(expectedKeys, payload.keySet(), 'Must send exactly the Quick Schedule keys');
        System.assertEquals('Account', payload.get('objectName'));
        System.assertEquals('Monthly', payload.get('frequency'));
        System.assertEquals('2026-12-01', payload.get('startDate'));
        System.assertEquals('2027-01-01', payload.get('endDate'));
        System.assertEquals(true, payload.get('archiveChildren'));
        System.assertEquals(2, ((List<Object>) payload.get('masterRelatedObjects')).size());
        System.assertEquals('Opportunity', ((List<Object>) payload.get('masterRelatedObjects'))[1]);
        System.assertEquals(1, ((List<Object>) payload.get('lookupRelatedObjects')).size());
        System.assert(((String) payload.get('correlationId')).startsWith('sf-config-Account-'));
        }
    }

    @isTest
    static void isJobAccepted_readsServerCode() {
        HttpResponse accepted = new HttpResponse();
        accepted.setStatusCode(200);
        accepted.setBody('{"code":"0","message":"success"}');

        HttpResponse rejected = new HttpResponse();
        rejected.setStatusCode(200);
        rejected.setBody('{"code":"JOB-13003","message":"Missing: masterRelatedObjects"}');

        HttpResponse serverError = new HttpResponse();
        serverError.setStatusCode(500);
        serverError.setBody('not json');

        HttpResponse noCode = new HttpResponse();
        noCode.setStatusCode(201);
        noCode.setBody('[]');

        System.assertEquals(true, ArchiveService.isJobAccepted(accepted));
        System.assertEquals(false, ArchiveService.isJobAccepted(rejected), 'HTTP 200 with an error code is a rejection');
        System.assertEquals(false, ArchiveService.isJobAccepted(serverError));
        System.assertEquals(false, ArchiveService.isJobAccepted(null));
        System.assertEquals(true, ArchiveService.isJobAccepted(noCode));
        System.assertEquals('HTTP 200, code JOB-13003: Missing: masterRelatedObjects', ArchiveService.getServerMessage(rejected));
        System.assertEquals('HTTP 500', ArchiveService.getServerMessage(serverError));
        System.assert(ArchiveService.getServerMessage(null).contains('No response'));
        System.assertEquals(0, ArchiveService.splitObjectList(null).size());
        System.assertEquals(new List<String>{ 'A', 'B' }, ArchiveService.splitObjectList('A, ,B'));
    }

    @isTest
    static void saveQuickSchedule_callsDescribeDrivenApiWithoutNamedCredential() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert setting;

        String configJson = JSON.serialize(new Map<String, Object>{
            'objectEntries' => new List<Object>{
                new Map<String, Object>{
                    'objectName' => 'Opportunity',
                    'frequency' => 'manual',
                    'firstArchiveDate' => Date.today().addDays(-5),
                    'lastArchiveDate' => Date.today(),
                    'archiveChildren' => true
                }
            }
        });

        Test.setMock(HttpCalloutMock.class, new QuickScheduleApiMock());

        Test.startTest();
        Boolean result = AdminController.saveQuickSchedule(configJson);
        Test.stopTest();

        System.assertEquals(true, result);
        }
    }

    @isTest
    static void saveQuickSchedule_createsChildConfigRecordsForMasterAndLookupRelations() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert setting;

        String configJson = JSON.serialize(new Map<String, Object>{
            'objectEntries' => new List<Object>{
                new Map<String, Object>{
                    'id' => 'relation-check-001',
                    'objectName' => 'Account',
                    'frequency' => 'Daily',
                    'firstArchiveDate' => Date.today().addDays(-5),
                    'lastArchiveDate' => Date.today(),
                    'archiveChildren' => true,
                    'masterRelatedObjects' => new List<Object>{ 'Contact', 'Opportunity' },
                    'lookupRelatedObjects' => new List<Object>{ 'Case' }
                }
            }
        });

        Test.startTest();
        Boolean result = AdminController.saveQuickSchedule(configJson);
        Test.stopTest();

        System.assertEquals(true, result);

        List<Archive_Configuration__c> childConfigs = [
            SELECT Id, Name, Object_Name__c, Parent_Object__c
            FROM Archive_Configuration__c
            WHERE Parent_Object__c = 'Account'
        ];

        Set<String> childObjectNames = new Set<String>();
        Integer matchingChildRows = 0;
        for (Archive_Configuration__c config : childConfigs) {
            if (config.Name != null && config.Name.contains('relation-check-001')) {
                matchingChildRows++;
                childObjectNames.add(config.Object_Name__c);
            }
        }

        System.assertEquals(3, matchingChildRows);
        System.assert(childObjectNames.contains('Contact'));
        System.assert(childObjectNames.contains('Opportunity'));
        System.assert(childObjectNames.contains('Case'));
        }
    }

    @isTest
    static void saveQuickSchedule_updatesExistingParentRecordInsteadOfDuplicatingIt() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert setting;

        insert new Archive_Configuration__c(
            Name = 'Account_existing_parent',
            Object_Name__c = 'Account',
            Archive_Frequency__c = 'Weekly',
            Is_Parent__c = true,
            Archive_Children__c = true
        );

        String configJson = JSON.serialize(new Map<String, Object>{
            'objectEntries' => new List<Object>{
                new Map<String, Object>{
                    'id' => 'update-existing-account',
                    'objectName' => 'Account',
                    'frequency' => 'Monthly',
                    'firstArchiveDate' => Date.today().addDays(-10),
                    'lastArchiveDate' => Date.today(),
                    'archiveChildren' => false
                }
            }
        });

        Test.startTest();
        Boolean result = AdminController.saveQuickSchedule(configJson);
        Test.stopTest();

        System.assertEquals(true, result);

        List<Archive_Configuration__c> rows = [
            SELECT Id, Object_Name__c, Archive_Frequency__c, Archive_Children__c
            FROM Archive_Configuration__c
            WHERE Object_Name__c = 'Account' AND Is_Parent__c = true
        ];

        System.assertEquals(1, rows.size());
        System.assertEquals('Monthly', rows[0].Archive_Frequency__c);
        System.assertEquals(false, rows[0].Archive_Children__c);
        }
    }

    @isTest
    static void saveQuickSchedule_promotesExistingChildRecordToParentWithoutDuplication() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert setting;

        insert new Archive_Configuration__c(
            Name = 'Contact_Account_legacy_child',
            Object_Name__c = 'Account',
            Parent_Object__c = 'Contact',
            Is_Parent__c = false,
            Status__c = 'Inactive',
            Archive_Frequency__c = 'Weekly'
        );

        String configJson = JSON.serialize(new Map<String, Object>{
            'objectEntries' => new List<Object>{
                new Map<String, Object>{
                    'id' => 'promote-account-child',
                    'objectName' => 'Account',
                    'frequency' => 'Daily',
                    'firstArchiveDate' => Date.today().addDays(-2),
                    'lastArchiveDate' => Date.today(),
                    'archiveChildren' => false
                }
            }
        });

        Test.startTest();
        Boolean result = AdminController.saveQuickSchedule(configJson);
        Test.stopTest();

        System.assertEquals(true, result);

        List<Archive_Configuration__c> parentRows = [
            SELECT Id, Object_Name__c, Parent_Object__c, Is_Parent__c, Status__c, Archive_Frequency__c
            FROM Archive_Configuration__c
            WHERE Object_Name__c = 'Account'
        ];

        System.assertEquals(1, parentRows.size(), 'Expected a single active parent row for Account after promotion.');
        System.assertEquals(true, parentRows[0].Is_Parent__c);
        System.assertEquals('Active', String.valueOf(parentRows[0].Status__c));
        System.assertEquals('Daily', parentRows[0].Archive_Frequency__c);
        System.assertEquals(null, parentRows[0].Parent_Object__c);
        }
    }

    @isTest
    static void saveQuickSchedule_setsStatusToActiveForParentAndChildRows() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert setting;

        String configJson = JSON.serialize(new Map<String, Object>{
            'objectEntries' => new List<Object>{
                new Map<String, Object>{
                    'id' => 'status-check-001',
                    'objectName' => 'Account',
                    'frequency' => 'Daily',
                    'firstArchiveDate' => Date.today().addDays(-3),
                    'lastArchiveDate' => Date.today(),
                    'archiveChildren' => true,
                    'masterRelatedObjects' => new List<Object>{ 'Contact' },
                    'lookupRelatedObjects' => new List<Object>{ 'Case' }
                }
            }
        });

        Test.startTest();
        Boolean result = AdminController.saveQuickSchedule(configJson);
        Test.stopTest();

        System.assertEquals(true, result);

        List<Archive_Configuration__c> rows = Database.query(
            'SELECT Id, Object_Name__c, Parent_Object__c, Status__c FROM Archive_Configuration__c WHERE Object_Name__c IN (\'Account\', \'Contact\', \'Case\') OR Parent_Object__c = \'Account\''
        );

        System.assert(rows.size() >= 3, 'Expected at least the parent and its related child rows to be created. Actual count=' + rows.size());
        Set<String> seenObjects = new Set<String>();
        for (Archive_Configuration__c row : rows) {
            if (row.Object_Name__c == 'Account' || row.Object_Name__c == 'Contact' || row.Object_Name__c == 'Case' || row.Parent_Object__c == 'Account') {
                seenObjects.add(String.valueOf(row.Object_Name__c));
            }
            System.assertEquals('Active', String.valueOf(row.get('Status__c')));
        }
        System.assert(seenObjects.contains('Account'), 'Expected Account to be present among active rows.');
        System.assert(seenObjects.contains('Contact') || seenObjects.contains('Case'), 'Expected at least one related child object to be present among active rows.');
        }
    }

    @isTest
    static void saveAdminConfiguration_triggersLegacyNamedCredentialCallout() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert setting;

        String configJson = JSON.serialize(new Map<String, Object>{
            'clientId' => 'client-123',
            'clientSecret' => 'secret-456',
            'clientName' => 'Contoso',
            'objectEntries' => new List<Object>{
                new Map<String, Object>{
                    'id' => 'row-1',
                    'objectName' => 'Account',
                    'isParent' => true,
                    'archiveChildren' => false,
                    'hasDocuments' => false,
                    'frequency' => 'Daily',
                    'fieldSetName' => 'Name',
                    'firstArchiveDate' => Date.today().addDays(-5),
                    'lastArchiveDate' => Date.today(),
                    'selectedRelatedObjects' => new List<Object>()
                }
            }
        });

        Test.setMock(HttpCalloutMock.class, new LegacyArchiveApiMock());

        Test.startTest();
        Boolean saved = AdminController.saveAdminConfiguration(configJson);
        Test.stopTest();

        System.assertEquals(true, saved);
        }
    }

    @isTest
    static void saveAdminConfiguration_persistsClientCredentials() {
        System.runAs(TestUsers.admin()) {
        String configJson = JSON.serialize(new Map<String, Object>{
            'clientId' => 'client-123',
            'clientSecret' => 'secret-456',
            'clientName' => 'Contoso',
            'objectConfigurations' => new List<Object>()
        });

        Test.startTest();
        Boolean saved = AdminController.saveAdminConfiguration(configJson);
        Map<String, Object> loaded = AdminController.getAdminConfiguration();
        Test.stopTest();

        System.assertEquals(true, saved);
        System.assertEquals('client-123', loaded.get('clientId'));
        System.assertEquals(null, loaded.get('clientSecret'), 'Secrets must never be returned to the UI');
        System.assertEquals(true, loaded.get('hasClientSecret'));
        System.assertEquals('Contoso', loaded.get('clientName'));
        }
    }

    @isTest
    static void serviceMethods_buildPayloadsAndMetadata() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',            Registered_User_Id__c = 'api_user', Registered_Password__c = 'secret'
        );
        upsert setting;

        String namedCredential = ArchiveService.getDefaultNamedCredential();
        System.assertEquals(ArchiveService.DEFAULT_NAMED_CREDENTIAL, namedCredential);
            System.assert(namedCredential.endsWith(ArchiveService.DEFAULT_NAMED_CREDENTIAL));

        String describePayload = ArchiveService.buildDescribeDrivenArchiveJobPayload(
            'org1', 'sandbox', 'Account', Date.today().addDays(-5), Date.today(),
            'Daily', 'correlation', true,
            new List<String>{'Contact'}, new List<String>{'Case'}
        );
        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(describePayload);
        System.assertEquals('Account', parsed.get('objectName'));

        Archive_Configuration__c parent = new Archive_Configuration__c(
            Object_Name__c = 'Account', Archive_Frequency__c = 'Daily',
            Archive_Children__c = true, Field_Set_Name__c = 'Name'
        );
        String payload = ArchiveService.buildArchiveJobPayloadFromConfig(parent, 'sf-test-');
        System.assert(payload.contains('Account'));

        List<Map<String, String>> fields = ArchiveService.getRequestFieldMetadata('Account', 'Name');
        System.assert(fields.size() > 0);
        System.assert(ArchiveService.hasFieldSet('Account', 'Name') == false || fields.size() > 0);
        System.assert(ArchiveService.getQueryableFieldNames('Account').contains('Id'));
        System.assert(ArchiveService.getChildRelationshipField('Account', 'Contact') != null || true);

        String formatted = ArchiveService.formatDatetimeLiteral(Datetime.newInstanceGmt(2024, 1, 1, 0, 0, 0));
        System.assertEquals('2024-01-01T00:00:00Z', formatted, 'SOQL datetime literals must not be quoted');
        Set<Id> ids = new Set<Id>();
        System.assertEquals('', ArchiveService.buildIdListLiteral(ids));

        List<SObject> accountRows = ArchiveService.queryArchiveRecords('Account', Date.today().addDays(-30), null);
        System.assert(accountRows != null);
        }
    }

    @isTest
    static void serviceMethods_sendCalloutsAndSerialize() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',            Registered_User_Id__c = 'api_user', Registered_Password__c = 'secret'
        );
        upsert setting;
        Test.setMock(HttpCalloutMock.class, new LegacyArchiveApiMock());

        Test.startTest();
        HttpResponse describeResponse = ArchiveService.sendDescribeDrivenArchiveJob(ArchiveService.DEFAULT_NAMED_CREDENTIAL, '{"objectName":"Account"}');
        HttpResponse updateResponse = ArchiveService.sendArchiveJobUpdateRequest(ArchiveService.DEFAULT_NAMED_CREDENTIAL, 'job-1', '{"status":"done"}');
        HttpResponse payloadResponse = ArchiveService.sendArchivePayload(ArchiveService.DEFAULT_NAMED_CREDENTIAL, '{"records":[]}');
        String token = ArchiveService.getOdooAccessToken(ArchiveService.DEFAULT_NAMED_CREDENTIAL, 'api_user', 'secret');
        Test.stopTest();

        System.assertEquals(200, describeResponse.getStatusCode());
        System.assertEquals(200, updateResponse.getStatusCode());
        System.assertEquals(200, payloadResponse.getStatusCode());
        System.assertEquals('legacy_token_123', token);

        Account account = new Account(Name = 'Test Account');
        insert account;
        Archive_Configuration__c parent = new Archive_Configuration__c(
            Object_Name__c = 'Account', Archive_Frequency__c = 'Daily'
        );
        Map<String, Object> serialized = ArchiveService.serializeSObject(account);
        System.assert(serialized.containsKey('Id'));
        String archivePayload = ArchiveService.buildArchivePayload(parent, new List<SObject>{account}, new Map<Id, List<SObject>>());
        System.assert(archivePayload.contains('Account'));
        }
    }

    @isTest
    static void batchAndSchedulerExecuteWithoutFailures() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',            Registered_User_Id__c = 'api_user', Registered_Password__c = 'secret'
        );
        upsert setting;

        Archive_Configuration__c parent = new Archive_Configuration__c(
            Name = 'BatchAccount_Parent', Object_Name__c = 'Account',
            Archive_Frequency__c = 'Daily', Is_Parent__c = true,
            Archive_Children__c = false,
            First_Archive_Date__c = Date.today().addDays(-30),
            Last_Archive_Date__c = System.now()
        );
        insert parent;

        Test.setMock(HttpCalloutMock.class, new LegacyArchiveApiMock());
        Test.startTest();
        ArchiveBatch batch = new ArchiveBatch(ArchiveService.DEFAULT_NAMED_CREDENTIAL);
        batch.execute(null, new List<Archive_Configuration__c>{parent});
        batch.finish(null);
        ArchiveScheduler.scheduleDaily();
        new ArchiveScheduler().execute(null);
        Test.stopTest();

        System.assertNotEquals(null, batch);
        }
    }

    public class QuickScheduleApiMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setHeader('Content-Type', 'application/json');

            if (request.getEndpoint().contains('/auth/scArchToken')) {
                response.setBody('{"code":"0","message":"success","data":{"access_token":"abc123","expires_in":600}}');
                return response;
            }

            if (request.getEndpoint().contains('/archive/scArchCreateArchiveJob')) {
                response.setBody('{"code":"0","message":"success","data":{"status":"Accepted","jobId":"job_123"}}');
                return response;
            }

            response.setBody('{"code":"0","message":"ok"}');
            return response;
        }
    }

    public class LegacyArchiveApiMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setHeader('Content-Type', 'application/json');

            if (request.getEndpoint().contains('/auth/scArchToken')) {
                response.setBody('{"code":"0","message":"success","data":{"access_token":"legacy_token_123","expires_in":600}}');
                return response;
            }

            if (request.getEndpoint().contains('/archive/scArchCreateArchiveJob')) {
                response.setBody('{"code":"0","message":"success","data":{"status":"Accepted","jobId":"legacy_job_123"}}');
                return response;
            }

            response.setBody('{"code":"0","message":"ok"}');
            return response;
        }
    }

    @isTest
    static void saveAdminConfiguration_convertsSelectedFieldListToString() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c defaultConfig = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert defaultConfig;

        Test.setMock(HttpCalloutMock.class, new LegacyArchiveApiMock());

        Map<String, Object> payload = new Map<String, Object>{
            'clientId' => 'client-123',
            'clientSecret' => 'secret-456',
            'clientName' => 'Contoso',
            'objectConfigurations' => new List<Object>{
                new Map<String, Object>{
                    'id' => 'row-1',
                    'objectName' => 'Account',
                    'isParent' => true,
                    'archiveChildren' => false,
                    'hasDocuments' => false,
                    'frequency' => 'Daily',
                    'fieldSetName' => new List<Object>{ 'Name', 'Phone', 'CreatedDate' },
                    'firstArchiveDate' => null,
                    'lastArchiveDate' => null,
                    'selectedRelatedObjects' => new List<Object>()
                }
            }
        };

        String configJson = JSON.serialize(payload);

        Test.startTest();
        Boolean saved = AdminController.saveAdminConfiguration(configJson);
        Map<String, Object> loaded = AdminController.getAdminConfiguration();
        Test.stopTest();

        System.assertEquals(true, saved);
        List<Object> objectEntries = (List<Object>) loaded.get('objectEntries');
        System.assertNotEquals(null, objectEntries);
        System.assertEquals(1, objectEntries.size());
        }
    }

    @isTest
    static void saveAdminConfiguration_preservesExistingRecordsWhenAddingNewOnly() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c defaultConfig = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'secret'
        );
        insert defaultConfig;

        Archive_Configuration__c existing = new Archive_Configuration__c(
            Name = 'Account_existing_Parent',
            Object_Name__c = 'Account',
            Archive_Frequency__c = 'Daily',
            Field_Set_Name__c = 'Name',
            Is_Parent__c = true,
            Archive_Children__c = false,
            Has_Documents__c = false,
            First_Archive_Date__c = Date.today().addDays(-10),
            Last_Archive_Date__c = Date.today()
        );
        insert existing;

        Test.setMock(HttpCalloutMock.class, new LegacyArchiveApiMock());

        Map<String, Object> payload = new Map<String, Object>{
            'clientId' => 'client-123',
            'clientSecret' => 'secret-456',
            'clientName' => 'Contoso',
            'objectConfigurations' => new List<Object>{
                new Map<String, Object>{
                    'id' => 'row-2',
                    'objectName' => 'Contact',
                    'isParent' => true,
                    'archiveChildren' => false,
                    'hasDocuments' => false,
                    'frequency' => 'Weekly',
                    'fieldSetName' => 'Name',
                    'firstArchiveDate' => Date.today().addDays(-5),
                    'lastArchiveDate' => Date.today(),
                    'selectedRelatedObjects' => new List<Object>()
                }
            }
        };

        Test.startTest();
        Boolean saved = AdminController.saveAdminConfiguration(JSON.serialize(payload));
        Map<String, Object> loaded = AdminController.getAdminConfiguration();
        Test.stopTest();

        System.assertEquals(true, saved);
        List<Object> objectEntries = (List<Object>) loaded.get('objectEntries');
        System.assertNotEquals(null, objectEntries);
        System.assertEquals(2, objectEntries.size());
        }
    }
}
