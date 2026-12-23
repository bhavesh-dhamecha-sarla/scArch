@IsTest
private class AdminControllerTest {
    @testSetup
    static void setupAdminPermission() {
        // Assign the packaged Admin permission set only if the running user doesn't already have it.
        List<PermissionSet> permissionSets = [
            SELECT Id FROM PermissionSet
            WHERE Name = 'Admin'
            LIMIT 1
        ];
        Boolean alreadyAssigned = !permissionSets.isEmpty() && ![
            SELECT Id FROM PermissionSetAssignment
            WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSetId = :permissionSets[0].Id
            LIMIT 1
        ].isEmpty();
        if (!permissionSets.isEmpty() && !alreadyAssigned) {
            insert new PermissionSetAssignment(
                AssigneeId = UserInfo.getUserId(),
                PermissionSetId = permissionSets[0].Id
            );
        }
    }

    @isTest
    static void registerInstance_usesClientSecretFromCustomSetting() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c config = new Admin_Config__c(
            Name = 'Default',
            Client_ID__c = 'client-123',
            Client_Name__c = 'Contoso',
            Registered_User_Id__c = 'user',
            Registered_Password__c = 'pass',
            Client_Secret__c = 'existing-secret',
            DB_Host__c = 'db.example.com'
        );
        insert config;

        Test.setMock(HttpCalloutMock.class, new MockHttpResponseGenerator());

        Test.startTest();
        Map<String, Object> result = AdminController.registerInstance('client-123', 'secret-456', '64.0');
        Test.stopTest();

        System.assertEquals('success', result.get('status'));
        Admin_Config__c updatedConfig = Admin_Config__c.getInstance('Default');
        System.assertEquals('secret-456', updatedConfig.Client_Secret__c);
        System.assertEquals('db.example.com', updatedConfig.DB_Host__c, 'Registering the instance must not change the database details');
        }
    }

    private class MockHttpResponseGenerator implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setHeader('Content-Type', 'application/json');

            if (request.getEndpoint().contains('/auth/scArchToken')) {
                response.setBody(JSON.serialize(new Map<String, Object>{
                    'code' => '0',
                    'message' => 'ok',
                    'data' => new Map<String, Object>{
                        'access_token' => 'token-123'
                    }
                }));
            } else {
                response.setBody(JSON.serialize(new Map<String, Object>{
                    'code' => '0',
                    'message' => 'ok',
                    'data' => new Map<String, Object>{
                        'instanceId' => '123',
                        'status' => 'active'
                    }
                }));
            }

            return response;
        }
    }

    @isTest
    static void saveObjectDetailConfiguration_savesClientSecretAndDbFields() {
        System.runAs(TestUsers.admin()) {
        insert new Admin_Config__c(Name = 'Default', Client_Secret__c = 'old-secret');

        Map<String, Object> payload = new Map<String, Object>{
            'clientSecret' => 'new-secret',
            'dbPass' => 'new-db',
            'dbHost' => 'db.example.com',
            'dbPort' => '5432',
            'dbName' => 'archive',
            'dbUser' => 'scarch',
            'objectEntries' => new List<Object>()
        };

        Test.startTest();
        AdminController.saveObjectDetailConfiguration(JSON.serialize(payload));
        Test.stopTest();

        Admin_Config__c cfg = Admin_Config__c.getInstance('Default');
        System.assertEquals('new-secret', cfg.Client_Secret__c);
        System.assertEquals('db.example.com', cfg.DB_Host__c);
        System.assertEquals('archive', cfg.DB_Name__c);
        System.assertEquals('scarch', cfg.DB_User__c);

        Map<String, Object> loaded = AdminController.getAdminConfiguration();
        System.assertEquals(null, loaded.get('clientSecret'), 'Secrets must never be returned to the UI');
        System.assertEquals(false, loaded.containsKey('hasDbPassword'), 'Database passwords are not kept in Salesforce');
        }
    }

    @isTest
    static void controllerMethods_returnOptionsAndConfiguration() {
        System.runAs(TestUsers.admin()) {
        Archive_Configuration__c config = new Archive_Configuration__c(
            Name = 'ControllerAccount', Object_Name__c = 'Account',
            Archive_Frequency__c = 'Daily', Is_Parent__c = true,
            Field_Set_Name__c = 'Name'
        );
        insert config;

        Test.startTest();
        List<AdminController.ObjectOption> objects = AdminController.getAllObjectOptions();
        List<AdminController.ObjectOption> fields = AdminController.getObjectFields('Account');
        List<AdminController.ObjectOption> related = AdminController.getRelatedObjects('Account');
        List<AdminController.ObjectOption> lookups = AdminController.getRelatedLookupObjects('Account');
        Map<String, Object> adminConfig = AdminController.getAdminConfiguration();
        Map<String, Object> company = AdminController.getCompanyInformation();
        Test.stopTest();

        System.assert(objects.size() > 0);
        System.assert(fields.size() > 0);
        System.assert(adminConfig != null);
        System.assert(company != null);
        }
    }

    @isTest
    static void updateAndDeleteArchiveConfiguration_work() {
        System.runAs(TestUsers.admin()) {
        Archive_Configuration__c config = new Archive_Configuration__c(
            Name = 'UpdateAccount_Parent', Object_Name__c = 'Account',
            Archive_Frequency__c = 'Weekly', Is_Parent__c = true,
            Status__c = 'Inactive', Archive_Children__c = false
        );
        insert config;

        String payload = JSON.serialize(new Map<String, Object>{
            'objectName' => 'Account', 'frequency' => 'Daily',
            'fieldSetName' => 'Name', 'isParent' => true,
            'status' => 'Active', 'archiveChildren' => true,
            'hasDocuments' => false, 'firstArchiveDate' => Date.today().addDays(-5),
            'lastArchiveDate' => Date.today(), 'selectedRelatedObjects' => new List<Object>{'Contact'},
            'masterRelatedObjects' => new List<Object>{'Opportunity'},
            'lookupRelatedObjects' => new List<Object>{'Case'}
        });

        Test.startTest();
        Boolean updated = AdminController.updateArchiveConfiguration(config.Id, payload);
        Boolean deleted = AdminController.deleteArchiveConfiguration(config.Id);
        Test.stopTest();

        System.assertEquals(true, updated);
        System.assertEquals(true, deleted);
        }
    }

    @isTest
    static void registerOrgAndRenewSubscription_returnSuccess() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default'
        );
        insert setting;
        Test.setMock(HttpCalloutMock.class, new RegistrationMock());

        // registerOrg saves settings, and Salesforce doesn't allow a callout after DML
        // in the same transaction, so renewal is tested separately below.
        Test.startTest();
        Map<String, Object> registered = AdminController.registerOrg(
            'Test', 'User', 'test@example.com', false, 'Test Company', 'America/New_York', null
        );
        Test.stopTest();

        System.assertEquals('success', registered.get('status'));
        }
    }

    @isTest
    static void renewSubscription_returnsSuccessAndStoresExpiry() {
        System.runAs(TestUsers.admin()) {
        insert new Admin_Config__c(Name = 'Default');
        Test.setMock(HttpCalloutMock.class, new RegistrationMock());

        Test.startTest();
        Map<String, Object> renewed = AdminController.renewSubscription('product-key');
        Test.stopTest();

        System.assertEquals('success', renewed.get('status'));
        System.assertEquals('2027-01-01', renewed.get('expiryDate'));
        Admin_Config__c cfg = Admin_Config__c.getInstance('Default');
        System.assertEquals('product-key', cfg.Product_Key__c);
        System.assertEquals('2027-01-01', cfg.Subscription_Expiry__c);
        }
    }

    private class RegistrationMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setHeader('Content-Type', 'application/json');
            if (request.getEndpoint().contains('/auth/scArchToken')) {
                response.setBody('{"code":"0","data":{"access_token":"token"}}');
            } else if (request.getEndpoint().contains('/init/scArchRegistration')) {
                response.setBody('{"code":"0","message":"success","data":{"credentials":{"userId":"user","password":"pass"},"productKey":"product-key","expiryDate":"2027-01-01","instanceId":"instance"}}');
            } else {
                response.setBody('{"code":"0","message":"success","data":{"status":"active","expiryDate":"2027-01-01"}}');
            }
            return response;
        }
    }
}
