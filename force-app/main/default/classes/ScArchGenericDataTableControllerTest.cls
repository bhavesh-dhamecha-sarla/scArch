@isTest
private class ScArchGenericDataTableControllerTest {
    @isTest
    static void testBuildTableModelUsesFieldSetFallbackAndPagination() {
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
        Map<String, Object> model = ScArchGenericDataTableController.buildTableModel(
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

    @isTest
    static void testConfigurationAndFieldMethods() {
        scArch_Archive_Configuration__c config = new scArch_Archive_Configuration__c(
            Name = 'GenericTableAccount', Object_Name__c = 'Account',
            Archive_Frequency__c = 'Daily', Is_Parent__c = true,
            Field_Set_Name__c = 'Name,Phone'
        );
        insert config;

        Test.startTest();
        List<ScArchGenericDataTableController.ObjectOption> options = ScArchGenericDataTableController.getConfigObjectOptions();
        String dateField = ScArchGenericDataTableController.getPreferredDateField('Account');
        String fieldSet = ScArchGenericDataTableController.getFieldSetNameForObject('Account');
        List<String> configuredFields = ScArchGenericDataTableController.getConfiguredFieldNamesForObject('Account');
        List<String> explicitFields = ScArchGenericDataTableController.getFieldNamesForFieldSet('Account', 'Name,Phone');
        Test.stopTest();

        System.assert(options.size() > 0);
        System.assertNotEquals(null, dateField);
        System.assertNotEquals(null, fieldSet);
        System.assert(configuredFields.size() > 0);
        System.assert(explicitFields.contains('Name'));
    }

    @isTest
    static void testPagedApiDataAndFallbackModel() {
        scArch_Admin_Config__c setting = new scArch_Admin_Config__c(
            Name = 'Default', Named_Credential__c = 'scArch_API',
            Registered_User_Id__c = 'api_user', Registered_Password__c = 'secret'
        );
        insert setting;
        Test.setMock(HttpCalloutMock.class, new GenericTableMock());

        Test.startTest();
        Map<String, Object> model = ScArchGenericDataTableController.getPagedApiData(
            'Account', '/archive/read/scArchQuery',
            new List<String>{'Id', 'Name'}, '{}', '{}', 1, 10
        );
        Test.stopTest();

        System.assertNotEquals(null, model);
        System.assertEquals(true, model.containsKey('rows'));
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
