@IsTest
private class ScArchAdminControllerTest {
    @testSetup
    static void setupAdminPermission() {
        List<PermissionSet> permissionSets = [SELECT Id FROM PermissionSet WHERE Name = 'scArch_Admin' LIMIT 1];
        if (!permissionSets.isEmpty()) {
            insert new PermissionSetAssignment(
                AssigneeId = UserInfo.getUserId(),
                PermissionSetId = permissionSets[0].Id
            );
        }
    }

    @isTest
    static void registerInstance_usesClientSecretFromCustomSetting() {
        scArch_Admin_Config__c config = new scArch_Admin_Config__c(
            Name = 'Default',
            Named_Credential__c = 'Test_Named_Credential',
            Client_ID__c = 'client-123',
            Client_Name__c = 'Contoso',
            Registered_User_Id__c = 'user',
            Registered_Password__c = 'pass',
            DB_Password__c = 'existing-secret'
        );
        insert config;

        Test.setMock(HttpCalloutMock.class, new MockHttpResponseGenerator());

        Test.startTest();
        Map<String, Object> result = ScArchAdminController.registerInstance('client-123', 'secret-456', '64.0');
        Test.stopTest();

        System.assertEquals('success', result.get('status'));
        scArch_Admin_Config__c updatedConfig = scArch_Admin_Config__c.getInstance('Default');
        System.assertEquals('secret-456', String.valueOf(updatedConfig.get('DB_Password__c')));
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
    static void controllerMethods_returnOptionsAndConfiguration() {
        scArch_Archive_Configuration__c config = new scArch_Archive_Configuration__c(
            Name = 'ControllerAccount', Object_Name__c = 'Account',
            Archive_Frequency__c = 'Daily', Is_Parent__c = true,
            Field_Set_Name__c = 'Name'
        );
        insert config;

        Test.startTest();
        List<ScArchAdminController.ObjectOption> objects = ScArchAdminController.getAllObjectOptions();
        List<ScArchAdminController.ObjectOption> fields = ScArchAdminController.getObjectFields('Account');
        List<ScArchAdminController.ObjectOption> related = ScArchAdminController.getRelatedObjects('Account');
        List<ScArchAdminController.ObjectOption> lookups = ScArchAdminController.getRelatedLookupObjects('Account');
        Map<String, Object> adminConfig = ScArchAdminController.getAdminConfiguration();
        Map<String, Object> company = ScArchAdminController.getCompanyInformation();
        Test.stopTest();

        System.assert(objects.size() > 0);
        System.assert(fields.size() > 0);
        System.assert(adminConfig != null);
        System.assert(company != null);
    }

    @isTest
    static void updateAndDeleteArchiveConfiguration_work() {
        scArch_Archive_Configuration__c config = new scArch_Archive_Configuration__c(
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
        Boolean updated = ScArchAdminController.updateArchiveConfiguration(config.Id, payload);
        Boolean deleted = ScArchAdminController.deleteArchiveConfiguration(config.Id);
        Test.stopTest();

        System.assertEquals(true, updated);
        System.assertEquals(true, deleted);
    }

    @isTest
    static void registerOrgAndRenewSubscription_returnSuccess() {
        scArch_Admin_Config__c setting = new scArch_Admin_Config__c(
            Name = 'Default', Named_Credential__c = 'Test_Named_Credential'
        );
        insert setting;
        Test.setMock(HttpCalloutMock.class, new RegistrationMock());

        Test.startTest();
        Map<String, Object> registered = ScArchAdminController.registerOrg(
            'Test', 'User', 'test@example.com', true, 'Test Company', 'America/New_York'
        );
        Map<String, Object> renewed = ScArchAdminController.renewSubscription('product-key');
        Test.stopTest();

        System.assertEquals('success', registered.get('status'));
        System.assertEquals('success', renewed.get('status'));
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
