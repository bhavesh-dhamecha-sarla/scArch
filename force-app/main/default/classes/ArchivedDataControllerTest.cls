@isTest
private class ArchivedDataControllerTest {
    @isTest
    static void testBuildTableModelUsesFieldSetFallbackAndPagination() {
        System.runAs(TestUsers.admin()) {
        Map<String, Object> payloadBody = new Map<String, Object>{
            'data' => new Map<String, Object>{
                'records' => new List<Object>{
                    new Map<String, Object>{'Id' => '001000000000001', 'Name' => 'Acme', 'CreatedDate' => '2024-01-01T00:00:00.000Z'},
                    new Map<String, Object>{'Id' => '001000000000002', 'Name' => 'Globex', 'CreatedDate' => '2024-01-02T00:00:00.000Z'}
                },
                'totalCount' => 2,
                'hasNext' => false
            }
        };

        Test.startTest();
        Map<String, Object> model = ArchivedDataController.buildTableModel(
            'Account',
            payloadBody,
            1,
            200,
            new List<String>{'Id', 'Name', 'CreatedDate'}
        );
        Test.stopTest();

        System.assertNotEquals(null, model.get('columns'));
        System.assertEquals(2, ((List<Map<String, Object>>) model.get('rows')).size());
        Map<String, Object> pagination = (Map<String, Object>) model.get('pagination');
        System.assertEquals(1, pagination.get('page'));
        System.assertEquals(false, pagination.get('hasNext'));
        }
    }

    @isTest
    static void testConfigurationAndFieldMethods() {
        System.runAs(TestUsers.admin()) {
        Archive_Configuration__c config = new Archive_Configuration__c(
            Name = 'GenericTableAccount', Object_Name__c = 'Account',
            Archive_Frequency__c = 'Daily', Is_Parent__c = true,
            Field_Set_Name__c = 'Name,Phone'
        );
        insert config;

        Test.startTest();
        List<ArchivedDataController.ObjectOption> options = ArchivedDataController.getConfigObjectOptions();
        String dateField = ArchivedDataController.getPreferredDateField('Account');
        String fieldSet = ArchivedDataController.getFieldSetNameForObject('Account');
        List<String> configuredFields = ArchivedDataController.getConfiguredFieldNamesForObject('Account');
        List<String> explicitFields = ArchivedDataController.getFieldNamesForFieldSet('Account', 'Name,Phone');
        Test.stopTest();

        System.assert(options.size() > 0);
        System.assertNotEquals(null, dateField);
        System.assertNotEquals(null, fieldSet);
        System.assert(configuredFields.size() > 0);
        System.assert(explicitFields.contains('Name'));
        }
    }

    @isTest
    static void testPagedApiDataAndFallbackModel() {
        System.runAs(TestUsers.admin()) {
        Admin_Config__c setting = new Admin_Config__c(
            Name = 'Default',            Registered_User_Id__c = 'api_user', Registered_Password__c = 'secret'
        );
        insert setting;
        insert new Archive_Configuration__c(Name = 'PagedAccount', Object_Name__c = 'Account', Is_Parent__c = true);
        Test.setMock(HttpCalloutMock.class, new GenericTableMock());

        Test.startTest();
        Map<String, Object> model = ArchivedDataController.getPagedApiData(
            'Account', '/archive/read/scArchQuery',
            new List<String>{'Id', 'Name'}, '{}', '{}', 1, 10
        );
        Test.stopTest();

        System.assertNotEquals(null, model);
        System.assertEquals(true, model.containsKey('rows'));
        }
    }

    @isTest
    static void testPagedApiDataRejectsObjectWithoutConfiguration() {
        System.runAs(TestUsers.admin()) {
        Boolean rejected = false;
        try {
            ArchivedDataController.getPagedApiData(
                'Contact', null, new List<String>{'Id'}, '{}', '{}', 1, 10
            );
        } catch (AuraHandledException e) {
            rejected = true;
        }
        System.assertEquals(true, rejected, 'Objects without an Archive Configuration must not be read');
        }
    }

    private class GenericTableMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setHeader('Content-Type', 'application/json');
            if (request.getEndpoint().contains('/auth/scArchToken')) {
                response.setBody('{"code":"0","data":{"access_token":"token"}}');
            } else {
                response.setBody('{"data":{"records":[{"Id":"001000000000001","Name":"Acme"}],"totalCount":1,"hasNext":false}}');
            }
            return response;
        }
    }
}
