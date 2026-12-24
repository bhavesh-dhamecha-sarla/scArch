/**
 * Covers AdminController paths not exercised by AdminControllerTest:
 * archive job submission, helper parsing/normalising, describe helpers,
 * and the error paths of registration, instance registration and renewal.
 * Also covers ArchiveService send/query helpers used by those paths.
 *
 * All test data is inserted before Test.startTest(), because Salesforce
 * does not allow a callout after DML in the same transaction.
 */
@IsTest
private class AdminControllerCoverageTest {
    private static Admin_Config__c insertSettings() {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',
            Registered_User_Id__c = 'api_user',
            Registered_Password__c = 'api_password',
            Client_ID__c = 'client-id',
            Client_Secret__c = 'client-secret'
        );
        insert setting;
        return setting;
    }

    // ---------- Archive job submission ----------

    @IsTest
    static void submitObjectDetailArchiveJobs_sendsOneJobPerParent() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        insert new Archive_Configuration__c(
            Name = 'Account_row1_Parent',
            Object_Name__c = 'Account',
            Is_Parent__c = true,
            Archive_Frequency__c = 'Daily',
            First_Archive_Date__c = Date.today().addDays(-30),
            Last_Archive_Date__c = System.now()
        );
        ServerMock mock = new ServerMock(200);
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        AdminController.submitObjectDetailArchiveJobs(ArchiveService.DEFAULT_NAMED_CREDENTIAL, new List<String>{ 'Account_row1_Parent' });
        Test.stopTest();

        System.assert(mock.jobCalls >= 1, 'An archive job should be sent for the parent configuration');
        }
    }

    @IsTest
    static void submitObjectDetailArchiveJobs_ignoresMissingInput() {
        System.runAs(TestUsers.admin()) {
        ServerMock mock = new ServerMock(200);
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        AdminController.submitObjectDetailArchiveJobs(null, new List<String>{ 'Anything' });
        AdminController.submitObjectDetailArchiveJobs(ArchiveService.DEFAULT_NAMED_CREDENTIAL, new List<String>());
        Test.stopTest();

        System.assertEquals(0, mock.totalCalls, 'No callout should be made without a credential or configurations');
        }
    }

    @IsTest
    static void submitQuickScheduleArchiveJobs_sendsDescribeDrivenJob() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        ServerMock mock = new ServerMock(200);
        Test.setMock(HttpCalloutMock.class, mock);

        List<Object> entries = new List<Object>{
            new Map<String, Object>{
                'objectName' => 'Account',
                'frequency' => 'Daily',
                'firstArchiveDate' => '2025-01-01',
                'lastArchiveDate' => '2025-06-30',
                'archiveChildren' => true,
                'masterRelatedObjects' => new List<Object>{ 'Opportunity' },
                'lookupRelatedObjects' => new List<Object>{ 'Contact' }
            },
            // Skipped: no frequency
            new Map<String, Object>{ 'objectName' => 'Contact' }
        };

        Test.startTest();
        AdminController.submitQuickScheduleArchiveJobs(ArchiveService.DEFAULT_NAMED_CREDENTIAL, entries);
        AdminController.submitQuickScheduleArchiveJobs(ArchiveService.DEFAULT_NAMED_CREDENTIAL, new List<Object>());
        Test.stopTest();

        System.assertEquals(1, mock.jobCalls, 'Exactly one job should be sent (the second entry is incomplete)');
        }
    }

    @IsTest
    static void submitQuickScheduleArchiveJobs_requiresDates() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        Test.setMock(HttpCalloutMock.class, new ServerMock(200));
        List<Object> entries = new List<Object>{
            new Map<String, Object>{ 'objectName' => 'Account', 'frequency' => 'Daily', 'lastArchiveDate' => '2025-06-30' }
        };

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.submitQuickScheduleArchiveJobs(ArchiveService.DEFAULT_NAMED_CREDENTIAL, entries);
        } catch (AuraHandledException e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed, 'A missing first archive date must be rejected');
        }
    }

    @IsTest
    static void submitQuickScheduleArchiveJobs_reportsServerError() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        Test.setMock(HttpCalloutMock.class, new ServerMock(500));
        List<Object> entries = new List<Object>{
            new Map<String, Object>{
                'objectName' => 'Account',
                'frequency' => 'Daily',
                'firstArchiveDate' => '2025-01-01',
                'lastArchiveDate' => '2025-06-30'
            }
        };

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.submitQuickScheduleArchiveJobs(ArchiveService.DEFAULT_NAMED_CREDENTIAL, entries);
        } catch (Exception e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed, 'A server error must be reported');
        }
    }

    // ---------- Helpers ----------

    @IsTest
    static void normalizeFieldSelectionValue_handlesAllInputTypes() {
        System.runAs(TestUsers.admin()) {
        System.assertEquals(null, AdminController.normalizeFieldSelectionValue(null));
        System.assertEquals('Name,Phone', AdminController.normalizeFieldSelectionValue(' Name, Phone ,Name, '));
        System.assertEquals('Name,Phone', AdminController.normalizeFieldSelectionValue(new List<Object>{ 'Name', null, ' Phone', 'Name' }));
        System.assertEquals('42', AdminController.normalizeFieldSelectionValue(42));
        System.assertEquals(null, AdminController.normalizeFieldSelectionValue(' , '));

        List<Object> many = new List<Object>();
        for (Integer i = 0; i < 40; i++) {
            many.add('Custom_Field_Number_' + i + '__c');
        }
        String longValue = AdminController.normalizeFieldSelectionValue(many);
        System.assert(longValue.length() <= 255, 'Value must fit the 255-character field');
        System.assert(!longValue.endsWith(','), 'Value must not end with a comma');
        }
    }

    @IsTest
    static void normalizeArchiveFrequency_mapsValues() {
        System.runAs(TestUsers.admin()) {
        System.assertEquals(null, AdminController.normalizeArchiveFrequency(' '));
        System.assertEquals('Weekly', AdminController.normalizeArchiveFrequency(' Weekly '));
        System.assertEquals('Daily', AdminController.normalizeArchiveFrequency('Manual'));
        System.assertEquals('Fortnightly', AdminController.normalizeArchiveFrequency('Fortnightly'));
        }
    }

    @IsTest
    static void isSystemField_recognisesSystemFields() {
        System.runAs(TestUsers.admin()) {
        System.assertEquals(true, AdminController.isSystemField(null));
        System.assertEquals(true, AdminController.isSystemField('Id'));
        System.assertEquals(true, AdminController.isSystemField('LastViewedDate'));
        System.assertEquals(true, AdminController.isSystemField('CreatedById'));
        System.assertEquals(false, AdminController.isSystemField('Name'));
        }
    }

    @IsTest
    static void rowKeyHelpers_buildAndExtractKeys() {
        System.runAs(TestUsers.admin()) {
        System.assertEquals('abc', AdminController.getRowKey('abc', 'Account'));
        System.assert(AdminController.getRowKey(null, 'Account').startsWith('Account_'));
        System.assert(String.isNotBlank(AdminController.getRowKey('', null)));

        System.assertEquals(null, AdminController.extractRowKeyFromName(null));
        System.assertEquals(null, AdminController.extractRowKeyFromName('Single'));
        System.assertEquals('row1', AdminController.extractRowKeyFromName('Account_row1_Parent'));
        System.assertEquals('row2', AdminController.extractRowKeyFromName('Contact_row2'));
        System.assertEquals(null, AdminController.extractRowKeyFromName('Parent_Child'));
        }
    }

    @IsTest
    static void buildObjectEntry_includesRelatedLists() {
        System.runAs(TestUsers.admin()) {
        Archive_Configuration__c config = new Archive_Configuration__c(
            Name = 'Account_row9_Parent',
            Object_Name__c = 'Account',
            Is_Parent__c = true,
            Archive_Frequency__c = 'Daily',
            Master_Related_Objects__c = 'Opportunity, Case',
            Lookup_Related_Objects__c = 'Contact'
        );
        insert config;

        Map<String, Object> entry = AdminController.buildObjectEntry(
            config,
            new Map<String, List<String>>{ 'row9' => new List<String>{ 'Opportunity' } }
        );

        System.assertEquals('row9', entry.get('id'));
        System.assertEquals('Account', entry.get('objectName'));
        System.assertEquals(2, ((List<String>) entry.get('masterRelatedObjects')).size());
        System.assertEquals(1, ((List<String>) entry.get('lookupRelatedObjects')).size());
        System.assertEquals(1, ((List<String>) entry.get('selectedRelatedObjects')).size());
        }
    }

    @IsTest
    static void dateParsers_acceptAllInputTypes() {
        System.runAs(TestUsers.admin()) {
        Date fallback = Date.newInstance(2000, 1, 1);
        Date d = Date.newInstance(2025, 3, 15);
        Datetime dt = Datetime.newInstance(2025, 3, 15, 10, 30, 0);

        System.assertEquals(fallback, AdminController.parseDateValue(null, fallback));
        System.assertEquals(d, AdminController.parseDateValue(d, fallback));
        System.assertEquals(d, AdminController.parseDateValue(dt, fallback));
        System.assertEquals(d, AdminController.parseDateValue('2025-03-15', fallback));
        System.assertEquals(fallback, AdminController.parseDateValue('not a date', fallback));
        System.assertEquals(fallback, AdminController.parseDateValue(42, fallback));

        Datetime dtFallback = Datetime.newInstance(2000, 1, 1, 0, 0, 0);
        System.assertEquals(dtFallback, AdminController.parseLastArchiveDateValue(null, dtFallback));
        System.assertEquals(dt, AdminController.parseLastArchiveDateValue(dt, dtFallback));
        // A date-only value becomes midnight on that day. Depending on the input type Apex
        // treats it as local or GMT midnight, so check the calendar day, not the hour.
        System.assert(isSameDay(AdminController.parseLastArchiveDateValue(d, dtFallback), d), 'Date input should keep its day');
        System.assert(isSameDay(AdminController.parseLastArchiveDateValue('2025-03-15', dtFallback), d), 'Date text should keep its day');
        System.assertEquals(dtFallback, AdminController.parseLastArchiveDateValue('not a date', dtFallback));
        System.assertEquals(dtFallback, AdminController.parseLastArchiveDateValue(42, dtFallback));
        }
    }

    private static Boolean isSameDay(Datetime value, Date expected) {
        return value != null && (value.date() == expected || value.dateGmt() == expected);
    }

    // ---------- Describe helpers and company info ----------

    @IsTest
    static void describeHelpers_handleValidAndInvalidObjects() {
        System.runAs(TestUsers.admin()) {
        System.assertEquals(0, AdminController.getRelatedObjects('').size());
        System.assertEquals(0, AdminController.getRelatedObjects('Not_An_Object__c').size());
        System.assertNotEquals(null, AdminController.getRelatedObjects('Account'));

        System.assertEquals(0, AdminController.getRelatedLookupObjects(null).size());
        System.assertEquals(0, AdminController.getRelatedLookupObjects('Not_An_Object__c').size());
        System.assertNotEquals(null, AdminController.getRelatedLookupObjects('Account'));
        }
    }

    @IsTest
    static void getCompanyInformation_returnsOrgAndUser() {
        System.runAs(TestUsers.admin()) {
        Map<String, Object> info = AdminController.getCompanyInformation();
        System.assertEquals(UserInfo.getOrganizationId(), String.valueOf(info.get('orgId')));
        System.assert(info.containsKey('email'));
        }
    }

    // ---------- Registration / instance / renewal error paths ----------

    @IsTest
    static void registerOrg_reportsServerError() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        Test.setMock(HttpCalloutMock.class, new ServerMock(500));

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.registerOrg('Test', 'User', 'test@example.com', false, 'Test Co', 'Asia/Kolkata', null);
        } catch (AuraHandledException e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed);
        }
    }

    @IsTest
    static void registerOrg_reportsRejectedRegistration() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        ServerMock mock = new ServerMock(200);
        mock.body = '{"code":"1","message":"Org already registered"}';
        Test.setMock(HttpCalloutMock.class, mock);

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.registerOrg('Test', 'User', 'test@example.com', false, 'Test Co', 'Asia/Kolkata', null);
        } catch (AuraHandledException e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed);
        }
    }

    @IsTest
    static void registerInstance_requiresClientCredentials() {
        System.runAs(TestUsers.admin()) {
        insert new Admin_Config__c(Name = 'Default');

        Boolean failed = false;
        try {
            AdminController.registerInstance(null, null, '66.0');
        } catch (AuraHandledException e) {
            failed = true;
        }
        System.assertEquals(true, failed, 'Client ID and secret are required');
        }
    }

    @IsTest
    static void registerInstance_reportsServerError() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        Test.setMock(HttpCalloutMock.class, new ServerMock(500));

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.registerInstance('client-id', 'client-secret', '66.0');
        } catch (AuraHandledException e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed);
        }
    }

    @IsTest
    static void registerInstance_reportsRejectedInstance() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        ServerMock mock = new ServerMock(200);
        mock.body = '{"code":"1","message":"Invalid client"}';
        Test.setMock(HttpCalloutMock.class, mock);

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.registerInstance('client-id', 'client-secret', '66.0');
        } catch (AuraHandledException e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed);
        }
    }

    @IsTest
    static void renewSubscription_rejectsBadInput() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        Boolean blankRejected = false;
        try {
            AdminController.renewSubscription(' ');
        } catch (AuraHandledException e) {
            blankRejected = true;
        }
        System.assertEquals(true, blankRejected, 'A blank product key must be rejected');
        }
    }

    @IsTest
    static void renewSubscription_reportsServerError() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        Test.setMock(HttpCalloutMock.class, new ServerMock(500));

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.renewSubscription('product-key');
        } catch (AuraHandledException e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed);
        }
    }

    @IsTest
    static void renewSubscription_reportsInvalidKey() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        ServerMock mock = new ServerMock(200);
        mock.body = '{"code":"1","message":"Invalid or expired Product Key."}';
        Test.setMock(HttpCalloutMock.class, mock);

        Boolean failed = false;
        Test.startTest();
        try {
            AdminController.renewSubscription('bad-key');
        } catch (AuraHandledException e) {
            failed = true;
        }
        Test.stopTest();

        System.assertEquals(true, failed);
        }
    }

    // ---------- ArchiveService helpers used by the paths above ----------

    @IsTest
    static void archiveService_sendHelpersAndChildQueries() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        Account acct = new Account(Name = 'Archive Test');
        insert acct;
        insert new Contact(LastName = 'Archive Contact', AccountId = acct.Id);
        ServerMock mock = new ServerMock(200);
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        HttpResponse updateResponse = ArchiveService.sendArchiveJobUpdateRequest(ArchiveService.DEFAULT_NAMED_CREDENTIAL, 'job-1', '{}');
        HttpResponse pushResponse = ArchiveService.sendArchivePayload(ArchiveService.DEFAULT_NAMED_CREDENTIAL, '{}');
        Test.stopTest();

        System.assertEquals(200, updateResponse.getStatusCode());
        System.assertEquals(200, pushResponse.getStatusCode());

        List<SObject> children = ArchiveService.queryChildRecords(
            'Contact', 'AccountId', new Set<Id>{ acct.Id }, Date.today().addDays(1), Datetime.now().addDays(-1)
        );
        System.assertEquals(1, children.size());
        System.assertNotEquals(null, ArchiveService.getChildRelationshipMetadata('Account', new List<String>{ 'Contact' }));
        }
    }

    @IsTest
    static void getParentConfigName_resolvesParentForEdits() {
        System.runAs(TestUsers.admin()) {
            Archive_Configuration__c parent = new Archive_Configuration__c(
                Name = 'Account_rowP_Parent', Object_Name__c = 'Account', Is_Parent__c = true, Archive_Frequency__c = 'Daily'
            );
            insert parent;
            Archive_Configuration__c child = new Archive_Configuration__c(
                Name = 'Account_Contact_Child', Object_Name__c = 'Contact', Parent_Object__c = 'Account', Is_Parent__c = false
            );
            Archive_Configuration__c orphan = new Archive_Configuration__c(
                Name = 'Orphan_Child', Object_Name__c = 'Case', Parent_Object__c = 'Opportunity', Is_Parent__c = false
            );
            insert new List<Archive_Configuration__c>{ child, orphan };

            System.assertEquals('Account_rowP_Parent', AdminController.getParentConfigName(parent));
            System.assertEquals('Account_rowP_Parent', AdminController.getParentConfigName(child), 'A child edit re-sends its parent job');
            System.assertEquals(null, AdminController.getParentConfigName(orphan), 'No job is sent without a parent');
            System.assertEquals(null, AdminController.getParentConfigName(
                new Archive_Configuration__c(Name = 'Loose', Is_Parent__c = false)
            ));
        }
    }

    @IsTest
    static void calloutLogging_masksSecrets() {
        String request = '{"userId":"api_user","password":"S3cret!","archiveStorage":{"username":"w","password":"db-pass"},'
            + '"runtimeKey":"consumer-key","runtimeToken":"consumer-secret"}';
        String masked = ArchiveService.maskSecrets(request);
        System.assert(!masked.contains('S3cret!'), masked);
        System.assert(!masked.contains('db-pass'), masked);
        System.assert(!masked.contains('consumer-secret'), masked);
        System.assert(masked.contains('"api_user"'), 'Non-secret values stay readable');
        System.assert(masked.contains('"password":"***"'), masked);

        String response = '{"code":"0","data":{"access_token":"abc.def","credentials":{"userId":"u","password":"p1"}}}';
        String maskedResponse = ArchiveService.maskSecrets(response);
        System.assert(!maskedResponse.contains('abc.def'), maskedResponse);
        System.assert(!maskedResponse.contains('"p1"'), maskedResponse);
        System.assertEquals(null, ArchiveService.maskSecrets(null));
    }

    // ---------- Registration: where archived data is stored ----------

    private static String customerStorageJson() {
        return JSON.serialize(new Map<String, Object>{
            'engine' => 'mssql',
            'host' => ' sql.customer.com ',
            'port' => '1433',
            'database' => 'customer_archive',
            'authentication' => 'sql_password',
            'username' => 'scarch_writer',
            'password' => 'S3cret!'
        });
    }

    @IsTest
    static void registerOrg_customerDatabase_sendsArchiveStorage() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        RegistrationCaptureMock mock = new RegistrationCaptureMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Map<String, Object> result = AdminController.registerOrg(
            'Test', 'User', 'test@example.com', true, 'Test Co', 'Asia/Kolkata', customerStorageJson()
        );
        Test.stopTest();

        System.assertEquals('success', result.get('status'));
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(mock.registrationBody);
        System.assertEquals(true, sent.get('dataHosted'), 'dataHosted must be true for a customer-managed database');
        System.assertEquals('callout:' + ArchiveService.CUSTOMER_STORAGE_NAMED_CREDENTIAL + '/init/scArchRegistration', mock.registrationEndpoint, 'Own-database registration goes to /api/v2');
        Map<String, Object> storage = (Map<String, Object>) sent.get('archiveStorage');
        System.assertEquals('mssql', storage.get('engine'));
        System.assertEquals('sql.customer.com', storage.get('host'), 'Values are trimmed');
        System.assertEquals(1433, storage.get('port'), 'Port is sent as a number');
        System.assertEquals('customer_archive', storage.get('database'));
        System.assertEquals('sql_password', storage.get('authentication'));
        System.assertEquals('scarch_writer', storage.get('username'));
        System.assertEquals('S3cret!', storage.get('password'));

        Admin_Config__c cfg = Admin_Config__c.getInstance('Default');
        System.assertEquals('sql.customer.com', cfg.DB_Host__c);
        System.assertEquals('1433', cfg.DB_Port__c);
        System.assertEquals('customer_archive', cfg.DB_Name__c);
        System.assertEquals('scarch_writer', cfg.DB_User__c);
        System.assert(!JSON.serialize(cfg).contains('S3cret!'), 'The database password must not be stored in Salesforce');
        }
    }

    @IsTest
    static void registerOrg_scArchDatabase_sendsNoArchiveStorage() {
        System.runAs(TestUsers.admin()) {
        insertSettings();
        RegistrationCaptureMock mock = new RegistrationCaptureMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        // Details passed by mistake must be ignored when scArch hosts the data.
        AdminController.registerOrg('Test', 'User', 'test@example.com', false, 'Test Co', 'Asia/Kolkata', customerStorageJson());
        Test.stopTest();

        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(mock.registrationBody);
        System.assertEquals(false, sent.get('dataHosted'));
        System.assertEquals(false, sent.containsKey('archiveStorage'));
        System.assertEquals('callout:' + ArchiveService.DEFAULT_NAMED_CREDENTIAL + '/init/scArchRegistration', mock.registrationEndpoint, 'scArch-hosted registration goes to /api/v1');
        }
    }

    @IsTest
    static void buildArchiveStorage_rejectsInvalidInput() {
        System.runAs(TestUsers.admin()) {
        Map<String, Object> valid = (Map<String, Object>) JSON.deserializeUntyped(customerStorageJson());
        List<String> badInputs = new List<String>{
            null,
            'not json',
            '{}'
        };
        for (String key : new List<String>{ 'engine', 'authentication', 'port' }) {
            Map<String, Object> copy = valid.clone();
            copy.put(key, key == 'port' ? (Object) '99999' : (Object) 'unsupported');
            badInputs.add(JSON.serialize(copy));
        }
        Map<String, Object> noPassword = valid.clone();
        noPassword.remove('password');
        badInputs.add(JSON.serialize(noPassword));
        Map<String, Object> textPort = valid.clone();
        textPort.put('port', 'abc');
        badInputs.add(JSON.serialize(textPort));

        for (String input : badInputs) {
            Boolean rejected = false;
            try {
                AdminController.buildArchiveStorage(input);
            } catch (AuraHandledException e) {
                rejected = true;
            }
            System.assertEquals(true, rejected, 'Input should be rejected: ' + input);
        }

        Boolean missingRejected = false;
        try {
            AdminController.registerOrg('Test', 'User', 'test@example.com', true, 'Test Co', 'Asia/Kolkata', null);
        } catch (AuraHandledException e) {
            missingRejected = true;
        }
        System.assertEquals(true, missingRejected, 'Own-database registration requires database details');
        }
    }

    private class RegistrationCaptureMock implements HttpCalloutMock {
        String registrationBody;
        String registrationEndpoint;

        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setHeader('Content-Type', 'application/json');
            response.setStatusCode(200);
            if (request.getEndpoint().contains('/init/scArchRegistration')) {
                registrationBody = request.getBody();
                registrationEndpoint = request.getEndpoint();
                response.setBody('{"code":"0","message":"success","data":{"credentials":{"userId":"user","password":"pass"},"productKey":"product-key","expiryDate":"2027-01-01"}}');
            } else {
                response.setBody('{"code":"0","data":{"access_token":"token"}}');
            }
            return response;
        }
    }

    // ---------- Mock ----------

    private class ServerMock implements HttpCalloutMock {
        Integer status;
        String body = '{"code":"0","message":"success","data":{"jobId":"job-1"}}';
        Integer totalCalls = 0;
        Integer jobCalls = 0;

        ServerMock(Integer status) {
            this.status = status;
        }

        public HttpResponse respond(HttpRequest request) {
            totalCalls++;
            HttpResponse response = new HttpResponse();
            response.setHeader('Content-Type', 'application/json');
            if (request.getEndpoint().contains('/auth/scArchToken')) {
                response.setStatusCode(200);
                response.setBody('{"code":"0","data":{"access_token":"token"}}');
                return response;
            }
            if (request.getEndpoint().contains('/archive/')) {
                jobCalls++;
            }
            response.setStatusCode(status);
            response.setBody(status >= 200 && status < 300 ? body : '{"code":"1","message":"error"}');
            return response;
        }
    }
}
