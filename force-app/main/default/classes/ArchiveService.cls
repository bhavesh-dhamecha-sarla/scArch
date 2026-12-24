public with sharing class ArchiveService {
    // Named Credentials shipped with the package; both use the Server External Credential.
    // Server_API (/api/v1) is used for every call. Server_API_v2 (/api/v2) is used only to
    // register an org whose archive is stored in the customer's own SQL Server database.
    // In a subscriber org the packaged credentials carry the package namespace
    // (e.g. Sc_Arch__Server_API), and callout: must use that full name.
    private static final String NAMESPACE_PREFIX = ArchiveService.class.getName().contains('.')
        ? ArchiveService.class.getName().substringBefore('.') + '__'
        : '';
    public static final String DEFAULT_NAMED_CREDENTIAL = NAMESPACE_PREFIX + 'Server_API';
    public static final String CUSTOMER_STORAGE_NAMED_CREDENTIAL = NAMESPACE_PREFIX + 'Server_API_v2';
    public class ArchiveResult {
        public Id configId;
        public Boolean success;
        public String message;
    }

    public static String getDefaultNamedCredential() {
        return DEFAULT_NAMED_CREDENTIAL;
    }

    // ---------- Callout logging (temporary, while the server integration stabilises) ----------
    // Set to false before AppExchange security review, or remove the System.debug calls.
    @TestVisible
    private static Boolean logCallouts = true;

    private static final Pattern SECRET_VALUES = Pattern.compile(
        '(?i)("(?:password|access_token|refresh_token|token|runtimeToken|clientSecret|client_secret|secret)"\\s*:\\s*)"[^"]*"'
    );

    // Hide secret values in a JSON body before it is written to a debug log.
    @TestVisible
    private static String maskSecrets(String body) {
        if (String.isBlank(body)) {
            return body;
        }
        return SECRET_VALUES.matcher(body).replaceAll('$1"***"');
    }

    // Send a request and log it and its response (secrets masked). Every scArch server call goes
    // through here so requests can be verified in debug logs.
    public static HttpResponse send(Http http, HttpRequest request) {
        if (logCallouts) {
            System.debug(LoggingLevel.INFO, 'scArch callout request: ' + request.getMethod() + ' ' + request.getEndpoint()
                + (String.isBlank(request.getHeader('Authorization')) ? '' : ' (Authorization: Bearer ***)')
                + '\nBody: ' + maskSecrets(request.getBody()));
        }
        try {
            HttpResponse response = http.send(request);
            if (logCallouts) {
                System.debug(LoggingLevel.INFO, 'scArch callout response: ' + response.getStatusCode() + ' ' + response.getStatus()
                    + ' for ' + request.getEndpoint() + '\nBody: ' + maskSecrets(response.getBody()));
            }
            return response;
        } catch (Exception e) {
            if (logCallouts) {
                System.debug(LoggingLevel.ERROR, 'scArch callout failed for ' + request.getEndpoint() + ': ' + e.getMessage());
            }
            throw e;
        }
    }

    public static Boolean isSandboxOrganization() {
        Organization org = [SELECT IsSandbox FROM Organization LIMIT 1];
        return org.IsSandbox;
    }

    public static String buildDescribeDrivenArchiveJobPayload(
        String orgId,
        String environment,
        String objectName,
        Date startDate,
        Date endDate,
        String frequency,
        String correlationId,
        Boolean archiveChildren,
        List<String> masterRelatedObjects,
        List<String> lookupRelatedObjects
    ) {
        Map<String, Object> payload = new Map<String, Object>();
        payload.put('orgId', orgId);
        payload.put('environment', environment);
        payload.put('objectName', objectName);
        payload.put('startDate', startDate != null ? String.valueOf(startDate) : null);
        payload.put('endDate', endDate != null ? String.valueOf(endDate) : null);
        payload.put('frequency', frequency);
        payload.put('correlationId', correlationId);
        // New fields for quick schedule: whether to archive children and any related child objects
        payload.put('archiveChildren', archiveChildren == true);
        payload.put('masterRelatedObjects', masterRelatedObjects == null ? new List<String>() : masterRelatedObjects);
        payload.put('lookupRelatedObjects', lookupRelatedObjects == null ? new List<String>() : lookupRelatedObjects);
        return JSON.serialize(payload);
    }

    /**
     * Builds the create-job request for a saved configuration in exactly the
     * same format Quick Schedule sends (the server resolves fields and children).
     */
    public static String buildArchiveJobPayloadFromConfig(Archive_Configuration__c parentConfig, String correlationPrefix) {
        return buildDescribeDrivenArchiveJobPayload(
            UserInfo.getOrganizationId(),
            isSandboxOrganization() ? 'sandbox' : 'production',
            parentConfig.Object_Name__c,
            parentConfig.First_Archive_Date__c,
            parentConfig.Last_Archive_Date__c != null ? parentConfig.Last_Archive_Date__c.date() : null,
            parentConfig.Archive_Frequency__c,
            correlationPrefix + parentConfig.Object_Name__c + '-' + String.valueOf(Crypto.getRandomLong()),
            parentConfig.Archive_Children__c == true,
            splitObjectList(parentConfig.Master_Related_Objects__c),
            splitObjectList(parentConfig.Lookup_Related_Objects__c)
        );
    }

    @TestVisible
    private static List<String> splitObjectList(String value) {
        List<String> names = new List<String>();
        if (String.isBlank(value)) {
            return names;
        }
        for (String part : value.split(',')) {
            if (String.isNotBlank(part)) {
                names.add(part.trim());
            }
        }
        return names;
    }

    /**
     * The server answers HTTP 200 even when it rejects a job, with the reason in
     * "code"/"message". A job is accepted only when HTTP is 2xx and code is "0" (or absent).
     */
    public static Boolean isJobAccepted(HttpResponse response) {
        if (response == null || response.getStatusCode() < 200 || response.getStatusCode() >= 300) {
            return false;
        }
        Map<String, Object> body = parseResponseBody(response);
        return body == null || !body.containsKey('code') || String.valueOf(body.get('code')) == '0';
    }

    public static String getServerMessage(HttpResponse response) {
        if (response == null) {
            return 'No response from the scArch server.';
        }
        Map<String, Object> body = parseResponseBody(response);
        String code = body != null && body.containsKey('code') ? String.valueOf(body.get('code')) : null;
        String message = body != null && body.containsKey('message') ? String.valueOf(body.get('message')) : null;
        return 'HTTP ' + response.getStatusCode()
            + (String.isNotBlank(code) ? ', code ' + code : '')
            + (String.isNotBlank(message) ? ': ' + message : '');
    }

    private static Map<String, Object> parseResponseBody(HttpResponse response) {
        try {
            Object parsed = JSON.deserializeUntyped(response.getBody());
            return parsed instanceof Map<String, Object> ? (Map<String, Object>) parsed : null;
        } catch (Exception e) {
            return null;
        }
    }

    private static List<Map<String, String>> ensureRequiredRequestFields(String objectName, List<Map<String, String>> fieldMetadata) {
        if (fieldMetadata == null) {
            fieldMetadata = new List<Map<String, String>>();
        }

        Set<String> existingFieldNames = new Set<String>();
        for (Map<String, String> field : fieldMetadata) {
            if (field != null && field.containsKey('name')) {
                existingFieldNames.add(String.valueOf(field.get('name')));
            }
        }

        if (!existingFieldNames.contains('Id')) {
            fieldMetadata.add(new Map<String, String>{
                'name' => 'Id',
                'type' => 'Id',
                'object' => objectName,
                'length' => '18'
            });
        }

        if (!existingFieldNames.contains('CreatedDate')) {
            fieldMetadata.add(new Map<String, String>{
                'name' => 'CreatedDate',
                'type' => 'DateTime',
                'object' => objectName,
                'length' => '0'
            });
        }

        return fieldMetadata;
    }

    public static List<Map<String, String>> getChildRelationshipMetadata(String parentObjectName, List<String> childObjectNames) {
        List<Map<String, String>> metadata = new List<Map<String, String>>();
        if (childObjectNames == null || childObjectNames.isEmpty()) {
            return metadata;
        }

        for (String childObjectName : childObjectNames) {
            if (String.isBlank(childObjectName)) {
                continue;
            }
            String relationshipField = getChildRelationshipField(parentObjectName, childObjectName);
            if (String.isBlank(relationshipField)) {
                continue;
            }
            metadata.add(new Map<String, String>{
                'childObject' => childObjectName,
                'relationshipField' => relationshipField
            });
        }
        return metadata;
    }

    public static HttpResponse sendDescribeDrivenArchiveJob(String namedCredentialName, String payloadJson) {
        Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');
        if (mainSetting == null || String.isBlank(mainSetting.Registered_User_Id__c) || String.isBlank(mainSetting.Registered_Password__c)) {
            throw new IllegalArgumentException('Registration credentials are required before sending a describe-driven archive job.');
        }

        String tokenCredential = String.isBlank(namedCredentialName) ? getDefaultNamedCredential() : namedCredentialName;
        String accessToken = getOdooAccessToken(tokenCredential, mainSetting.Registered_User_Id__c, mainSetting.Registered_Password__c);

        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:' + tokenCredential + '/archive/scArchCreateArchiveJob');
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('Authorization', 'Bearer ' + accessToken);
        request.setHeader('X-Principal', 'scArch_Principal');
        request.setBody(payloadJson);

        Http http = new Http();
        HttpResponse response = send(http, request);

        System.debug('ScArch describe-driven archive response status: ' + response.getStatusCode());

        return response;
    }

    public static HttpResponse sendArchiveJobUpdateRequest(String namedCredentialName, String jobId, String payloadJson) {
        if (String.isBlank(namedCredentialName)) {
            throw new IllegalArgumentException('Named credential name is required for archive job update request.');
        }
        if (String.isBlank(jobId)) {
            throw new IllegalArgumentException('Job id is required for archive job update request.');
        }

        Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');
        if (mainSetting == null || String.isBlank(mainSetting.Registered_User_Id__c) || String.isBlank(mainSetting.Registered_Password__c)) {
            throw new IllegalArgumentException('Registration credentials are required before updating an archive job.');
        }

        String accessToken = getOdooAccessToken(namedCredentialName, mainSetting.Registered_User_Id__c, mainSetting.Registered_Password__c);

        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:' + namedCredentialName + '/archive/jobs/' + jobId + '/scArchUpdateArchiveJob');
        request.setMethod('PUT');
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('Authorization', 'Bearer ' + accessToken);
        request.setHeader('X-Principal', 'scArch_Principal');
        request.setBody(payloadJson);


        Http http = new Http();
        HttpResponse response = send(http, request);

        System.debug('ScArch archive update response status: ' + response.getStatusCode());

        return response;
    }

    public static String getOdooAccessToken(String namedCredentialName, String userId, String password) {
        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:' + namedCredentialName + '/auth/scArchToken');
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('X-Principal', 'scArch_Principal');
        request.setBody(JSON.serialize(new Map<String, Object>{
            'userId' => userId,
            'password' => password
        }));

        Http http = new Http();
        HttpResponse response = send(http, request);

        if (response.getStatusCode() < 200 || response.getStatusCode() >= 300) {
            throw new CalloutException('Token request failed with status ' + response.getStatusCode() + '.');
        }

        Map<String, Object> responseBody = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
        if (responseBody == null || !responseBody.containsKey('code')) {
            throw new CalloutException('Token response did not include a code.');
        }

        String code = String.valueOf(responseBody.get('code'));
        String message = responseBody.containsKey('message') ? String.valueOf(responseBody.get('message')) : '';
        Object dataObj = responseBody.get('data');

        if (code != '0' || dataObj == null) {
            throw new CalloutException(String.isBlank(message) ? 'Token request failed.' : message);
        }

        Map<String, Object> data = (Map<String, Object>) dataObj;
        if (data == null || !data.containsKey('access_token')) {
            throw new CalloutException('Token response did not include access_token.');
        }

        return String.valueOf(data.get('access_token'));
    }

    public static List<Map<String, String>> getRequestFieldMetadata(String objectName, String fieldSetName) {
        if (String.isBlank(objectName)) {
            return new List<Map<String, String>>();
        }

        List<Map<String, String>> fieldMetadata;

        if (String.isBlank(fieldSetName)) {
            fieldMetadata = getQueryableFieldMetadata(objectName);
        } else {
            List<String> fieldNames = parseConfiguredFieldNames(fieldSetName);
            if (!fieldNames.isEmpty() && !hasFieldSet(objectName, fieldSetName)) {
                fieldMetadata = getMetadataForSelectedFieldNames(objectName, fieldNames);
            } else {
                fieldMetadata = getFieldSetMetadata(objectName, fieldSetName);
                if (fieldMetadata == null || fieldMetadata.isEmpty()) {
                    if (!fieldNames.isEmpty()) {
                        fieldMetadata = getMetadataForSelectedFieldNames(objectName, fieldNames);
                    } else {
                        fieldMetadata = getQueryableFieldMetadata(objectName);
                    }
                }
            }
        }

        return ensureRequiredRequestFields(objectName, fieldMetadata);
    }

    public static Boolean hasFieldSet(String objectName, String fieldSetName) {
        if (String.isBlank(objectName) || String.isBlank(fieldSetName)) {
            return false;
        }

        Schema.SObjectType sobjectType = Schema.getGlobalDescribe().get(objectName);
        if (sobjectType == null) {
            return false;
        }

        Map<String, Schema.FieldSet> fieldSets = sobjectType.getDescribe().fieldSets.getMap();
        return fieldSets != null && fieldSets.containsKey(fieldSetName.trim());
    }

    private static List<String> parseConfiguredFieldNames(String fieldSetName) {
        if (String.isBlank(fieldSetName)) {
            return new List<String>();
        }

        List<String> result = new List<String>();
        for (String token : fieldSetName.split(',')) {
            String fieldName = token.trim();
            if (String.isNotBlank(fieldName)) {
                result.add(fieldName);
            }
        }
        return result;
    }

    private static List<Map<String, String>> getMetadataForSelectedFieldNames(String objectName, List<String> fieldNames) {
        if (String.isBlank(objectName) || fieldNames == null || fieldNames.isEmpty()) {
            return new List<Map<String, String>>();
        }

        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        if (!globalDescribe.containsKey(objectName)) {
            return new List<Map<String, String>>();
        }

        Map<String, Schema.SObjectField> fieldMap = globalDescribe.get(objectName).getDescribe().fields.getMap();
        List<Map<String, String>> fieldMetadata = new List<Map<String, String>>();
        Set<String> seen = new Set<String>();

        for (String fieldName : fieldNames) {
            if (String.isBlank(fieldName) || seen.contains(fieldName)) {
                continue;
            }
            if (!fieldMap.containsKey(fieldName)) {
                continue;
            }

            Schema.DescribeFieldResult fieldDescribe = fieldMap.get(fieldName).getDescribe();
            fieldMetadata.add(new Map<String, String>{
                'name' => fieldDescribe.getName(),
                'type' => String.valueOf(fieldDescribe.getType()),
                'object' => objectName,
                'length' => String.valueOf(fieldDescribe.getLength())
            });
            seen.add(fieldName);
        }

        return fieldMetadata;
    }

    public static List<Map<String, String>> getFieldSetMetadata(String objectName, String fieldSetName) {
        if (String.isBlank(objectName) || String.isBlank(fieldSetName)) {
            return new List<Map<String, String>>();
        }

        Schema.SObjectType sobjectType = Schema.getGlobalDescribe().get(objectName);
        if (sobjectType == null) {
            return new List<Map<String, String>>();
        }

        Map<String, Schema.FieldSet> fieldSets = sobjectType.getDescribe().fieldSets.getMap();
        if (fieldSets == null || !fieldSets.containsKey(fieldSetName)) {
            return new List<Map<String, String>>();
        }

        List<Map<String, String>> fieldMetadata = new List<Map<String, String>>();
        Set<String> seenFields = new Set<String>();

        for (Schema.FieldSetMember member : fieldSets.get(fieldSetName).getFields()) {
            String fieldPath = member.getFieldPath();
            if (String.isBlank(fieldPath) || seenFields.contains(fieldPath)) {
                continue;
            }

            fieldMetadata.add(new Map<String, String>{
                'name' => fieldPath,
                'type' => String.valueOf(member.getType()),
                'object' => objectName,
                'length' => '0'
            });
            seenFields.add(fieldPath);
        }

        return fieldMetadata;
    }

    public static List<String> getQueryableFieldNames(String objectName) {
        Schema.SObjectType sobjectType = Schema.getGlobalDescribe().get(objectName);
        if (sobjectType == null) {
            return new List<String>{'Id'};
        }

        List<String> fieldNames = new List<String>();
        Schema.DescribeSObjectResult describe = sobjectType.getDescribe();
        for (Schema.SObjectField field : describe.fields.getMap().values()) {
            Schema.DescribeFieldResult fieldDescribe = field.getDescribe();
            if (!fieldDescribe.isAccessible() || fieldDescribe.isDeprecatedAndHidden()) {
                continue;
            }
            if (fieldDescribe.getType() == Schema.DisplayType.BASE64) {
                continue;
            }
            fieldNames.add(fieldDescribe.getName());
        }

        if (!fieldNames.contains('Id')) {
            fieldNames.add('Id');
        }
        return fieldNames;
    }

    public static List<Map<String, String>> getQueryableFieldMetadata(String objectName) {
        Schema.SObjectType sobjectType = Schema.getGlobalDescribe().get(objectName);
        if (sobjectType == null) {
            return new List<Map<String, String>>{
                new Map<String, String>{'name' => 'Id', 'type' => 'Id'}
            };
        }
        List<Map<String, String>> fieldMetadata = new List<Map<String, String>>();
        Schema.DescribeSObjectResult describe = sobjectType.getDescribe();
        Boolean hasId = false;

        for (Schema.SObjectField field : describe.fields.getMap().values()) {
            Schema.DescribeFieldResult fieldDescribe = field.getDescribe();
            if (!fieldDescribe.isAccessible() || fieldDescribe.isDeprecatedAndHidden()) {
                continue;
            }
            if (fieldDescribe.getType() == Schema.DisplayType.BASE64) {
                continue;
            }

            String fieldName = fieldDescribe.getName();
            String fieldType = String.valueOf(fieldDescribe.getType());
            Integer fldLength = 0;
            try {
                fldLength = fieldDescribe.getLength();
            } catch (Exception e) {
                fldLength = 0;
            }

            fieldMetadata.add(new Map<String, String>{
                'name' => fieldName,
                'type' => fieldType,
                'object' => objectName,
                'length' => String.valueOf(fldLength)
            });
            if (fieldName == 'Id') {
                hasId = true;
            }
        }

        if (!hasId) {
            fieldMetadata.add(new Map<String, String>{'name' => 'Id', 'type' => 'Id', 'object' => objectName, 'length' => '0'});
        }
        return fieldMetadata;
    }

    // Only allow real, queryable sObject / field API names into dynamic SOQL.
    @TestVisible
    private static String requireQueryableObject(String objectName) {
        Schema.SObjectType sType = String.isBlank(objectName) ? null : Schema.getGlobalDescribe().get(objectName);
        if (sType == null || !sType.getDescribe().isQueryable()) {
            throw new IllegalArgumentException('Object is not available for archiving: ' + objectName);
        }
        return sType.getDescribe().getName();
    }

    @TestVisible
    private static String requireField(String objectName, String fieldName) {
        Schema.SObjectField field = String.isBlank(fieldName)
            ? null
            : Schema.getGlobalDescribe().get(objectName).getDescribe().fields.getMap().get(fieldName);
        if (field == null) {
            throw new IllegalArgumentException('Field ' + fieldName + ' does not exist on ' + objectName);
        }
        return field.getDescribe().getName();
    }

    public static List<SObject> queryArchiveRecords(String objectName, Date firstArchiveDate, Datetime lastArchiveDate) {
        objectName = requireQueryableObject(objectName);
        List<String> fields = getQueryableFieldNames(objectName);
        String fieldList = String.join(fields, ', ');

        List<String> whereClauses = new List<String>();
        if (lastArchiveDate != null) {
            whereClauses.add('LastModifiedDate > ' + formatDatetimeLiteral(lastArchiveDate));
        }
        if (firstArchiveDate != null) {
            Datetime upperBound = Datetime.newInstance(firstArchiveDate, Time.newInstance(23, 59, 59, 999));
            whereClauses.add('LastModifiedDate <= ' + formatDatetimeLiteral(upperBound));
        }

        String query = 'SELECT ' + fieldList + ' FROM ' + objectName;
        if (!whereClauses.isEmpty()) {
            query += ' WHERE ' + String.join(whereClauses, ' AND ');
        }

        // USER_MODE enforces the running user's object, field and sharing access.
        return Database.query(query, AccessLevel.USER_MODE);
    }

    public static List<SObject> queryChildRecords(String childObjectName, String childForeignKey, Set<Id> parentIds, Date firstArchiveDate, Datetime lastArchiveDate) {
        childObjectName = requireQueryableObject(childObjectName);
        childForeignKey = requireField(childObjectName, childForeignKey);
        List<String> fields = getQueryableFieldNames(childObjectName);
        if (!fields.contains(childForeignKey)) {
            fields.add(childForeignKey);
        }
        String fieldList = String.join(fields, ', ');

        List<String> whereClauses = new List<String>();
        whereClauses.add(childForeignKey + ' IN (' + buildIdListLiteral(parentIds) + ')');
        if (lastArchiveDate != null) {
            whereClauses.add('LastModifiedDate > ' + formatDatetimeLiteral(lastArchiveDate));
        }
        if (firstArchiveDate != null) {
            Datetime upperBound = Datetime.newInstance(firstArchiveDate, Time.newInstance(23, 59, 59, 999));
            whereClauses.add('LastModifiedDate <= ' + formatDatetimeLiteral(upperBound));
        }

        String query = 'SELECT ' + fieldList + ' FROM ' + childObjectName + ' WHERE ' + String.join(whereClauses, ' AND ');
        return Database.query(query, AccessLevel.USER_MODE);
    }

    public static String formatDatetimeLiteral(Datetime dt) {
        // SOQL datetime literals must NOT be quoted.
        return dt.formatGMT('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
    }

    public static String buildIdListLiteral(Set<Id> ids) {
        List<String> quotedIds = new List<String>();
        for (Id recordId : ids) {
            quotedIds.add('\'' + String.escapeSingleQuotes(String.valueOf(recordId)) + '\'');
        }
        return String.join(quotedIds, ', ');
    }

    public static String getChildRelationshipField(String parentObjectName, String childObjectName) {
        Schema.SObjectType parentType = Schema.getGlobalDescribe().get(parentObjectName);
        if (parentType == null) {
            return null;
        }

        Schema.DescribeSObjectResult parentDescribe = parentType.getDescribe();
        for (Schema.ChildRelationship childRel : parentDescribe.getChildRelationships()) {
            Schema.DescribeSObjectResult childDescribe = childRel.getChildSObject().getDescribe();
            if (childDescribe.getName() == childObjectName) {
                Schema.SObjectField childField = childRel.getField();
                return childField.getDescribe().getName();
            }
        }
        return null;
    }

    public static Map<String, Object> serializeSObject(SObject record) {
        Map<String, Object> serialized = new Map<String, Object>();
        for (String fieldName : record.getPopulatedFieldsAsMap().keySet()) {
            serialized.put(fieldName, record.get(fieldName));
        }
        return serialized;
    }

    public static String buildArchivePayload(Archive_Configuration__c parentConfig, List<SObject> parentRecords, Map<Id, List<SObject>> childRecordsByParentId) {
        Map<String, Object> payload = new Map<String, Object>();
        payload.put('archiveRunAt', System.now().formatGMT('yyyy-MM-dd\'T\'HH:mm:ss\'Z\''));
        payload.put('objectName', parentConfig.Object_Name__c);
        payload.put('frequency', parentConfig.Archive_Frequency__c);
        payload.put('archiveChildren', parentConfig.Archive_Children__c);
        payload.put('hasDocuments', parentConfig.Has_Documents__c);
        payload.put('firstArchiveDate', parentConfig.First_Archive_Date__c);
        payload.put('previousArchiveDate', parentConfig.Last_Archive_Date__c);

        List<Map<String, Object>> parentPayloadRecords = new List<Map<String, Object>>();
        for (SObject parentRecord : parentRecords) {
            Map<String, Object> recordMap = serializeSObject(parentRecord);
            Map<String, Object> children = new Map<String, Object>();
            if (childRecordsByParentId.containsKey((Id) parentRecord.get('Id'))) {
                for (SObject childRecord : childRecordsByParentId.get((Id) parentRecord.get('Id'))) {
                    String childObjectName = String.valueOf(childRecord.getSObjectType());
                    if (!children.containsKey(childObjectName)) {
                        children.put(childObjectName, new List<Object>());
                    }
                    ((List<Object>) children.get(childObjectName)).add(serializeSObject(childRecord));
                }
            }
            if (!children.isEmpty()) {
                recordMap.put('childRecords', children);
            }
            parentPayloadRecords.add(recordMap);
        }

        payload.put('records', parentPayloadRecords);
        return JSON.serialize(payload);
    }

    public static HttpResponse sendArchivePayload(String namedCredentialName, String payloadJson) {
        if (String.isBlank(namedCredentialName)) {
            throw new IllegalArgumentException('Named credential name is required for archive push.');
        }

        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:' + namedCredentialName + '/archive/scArchCreateArchiveJob');
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setBody(payloadJson);

        Http http = new Http();
        return send(http, request);
    }
}
