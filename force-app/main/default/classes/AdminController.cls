public with sharing class AdminController {
    public class ObjectOption implements Comparable {
        @AuraEnabled public String label { get; set; }
        @AuraEnabled public String value { get; set; }

        public ObjectOption(String label, String value) {
            this.label = label;
            this.value = value;
        }

        public Integer compareTo(Object obj) {
            ObjectOption other = (ObjectOption) obj;
            return String.valueOf(label).toLowerCase().compareTo(String.valueOf(other.label).toLowerCase());
        }
    }

    @future(callout=true)
    public static void triggerArchiveJobsFuture(String namedCredentialName, List<String> parentConfigNames) {
        if (Test.isRunningTest()) {
            return;
        }
        submitObjectDetailArchiveJobs(namedCredentialName, parentConfigNames);
    }

    @future(callout=true)
    public static void triggerQuickScheduleJobsFuture(String namedCredentialName, String configJson) {
        if (Test.isRunningTest()) {
            return;
        }
        if (String.isBlank(configJson)) {
            return;
        }

        Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(configJson);
        List<Object> configuredObjects = config.get('objectEntries') instanceof List<Object>
            ? (List<Object>) config.get('objectEntries')
            : null;

        submitQuickScheduleArchiveJobs(namedCredentialName, configuredObjects);
    }

    @TestVisible
    private static void submitObjectDetailArchiveJobs(String namedCredentialName, List<String> parentConfigNames) {
        if (String.isBlank(namedCredentialName) || parentConfigNames == null || parentConfigNames.isEmpty()) {
            return;
        }

        // Same request as Quick Schedule, built from the saved parent configuration.
        for (Archive_Configuration__c parentConfig : [
            SELECT Id, Name, Object_Name__c, Archive_Frequency__c, Archive_Children__c,
                   First_Archive_Date__c, Last_Archive_Date__c,
                   Master_Related_Objects__c, Lookup_Related_Objects__c
            FROM Archive_Configuration__c
            WHERE Name IN :parentConfigNames WITH USER_MODE
        ]) {
            if (String.isBlank(parentConfig.Object_Name__c) || String.isBlank(parentConfig.Archive_Frequency__c)
                || parentConfig.First_Archive_Date__c == null || parentConfig.Last_Archive_Date__c == null) {
                System.debug(LoggingLevel.ERROR, 'scArch archive job not sent for ' + parentConfig.Name
                    + ': object, frequency, first and last archive date are required.');
                continue;
            }

            String payload = ArchiveService.buildArchiveJobPayloadFromConfig(parentConfig, 'sf-config-');
            HttpResponse response = ArchiveService.sendDescribeDrivenArchiveJob(namedCredentialName, payload);
            if (!ArchiveService.isJobAccepted(response)) {
                System.debug(LoggingLevel.ERROR, 'scArch archive job rejected for ' + parentConfig.Object_Name__c
                    + ' (' + ArchiveService.getServerMessage(response) + ')');
            }
        }
    }

    @TestVisible
    private static void submitQuickScheduleArchiveJobs(String namedCredentialName, List<Object> configuredObjects) {
        if (configuredObjects == null || configuredObjects.isEmpty()) {
            return;
        }

        for (Object obj : configuredObjects) {
            Map<String, Object> objConfig = (Map<String, Object>) obj;
            String objectName = (String) objConfig.get('objectName');
            String frequency = (String) objConfig.get('frequency');
            Object startDateObj = objConfig.get('firstArchiveDate');
            Object endDateObj = objConfig.get('lastArchiveDate');
            // New fields: archiveChildren flag and lookup related objects list
            Boolean archiveChildren = false;
            if (objConfig.containsKey('archiveChildren') && objConfig.get('archiveChildren') instanceof Boolean) {
                archiveChildren = (Boolean) objConfig.get('archiveChildren');
            }

            List<String> lookupRelatedObjects = new List<String>();
            if (objConfig.containsKey('lookupRelatedObjects') && objConfig.get('lookupRelatedObjects') instanceof List<Object>) {
                for (Object o : (List<Object>) objConfig.get('lookupRelatedObjects')) {
                    if (o != null) lookupRelatedObjects.add(String.valueOf(o));
                }
            }

            if (String.isBlank(objectName) || String.isBlank(frequency)) {
                continue;
            }

            Date startDate = parseDateValue(startDateObj, null);
            Date endDate = parseDateValue(endDateObj, null);
            if (startDate == null) {
                throw new AuraHandledException('First Date of Archive is required for object: ' + objectName);
            }
            if (endDate == null) {
                throw new AuraHandledException('Last Date of Archive is required for object: ' + objectName);
            }

            String correlationId = 'sf-quick-' + objectName + '-' + String.valueOf(Crypto.getRandomLong());
            // Also extract masterRelatedObjects for the remote payload
            List<String> masterRelatedObjects = new List<String>();
            if (objConfig.containsKey('masterRelatedObjects') && objConfig.get('masterRelatedObjects') instanceof List<Object>) {
                for (Object o : (List<Object>) objConfig.get('masterRelatedObjects')) {
                    if (o != null) masterRelatedObjects.add(String.valueOf(o));
                }
            }

            String payload = ArchiveService.buildDescribeDrivenArchiveJobPayload(
                UserInfo.getOrganizationId(),
                ArchiveService.isSandboxOrganization() ? 'sandbox' : 'production',
                objectName,
                startDate,
                endDate,
                frequency,
                correlationId,
                archiveChildren,
                masterRelatedObjects,
                lookupRelatedObjects
            );

            HttpResponse response = ArchiveService.sendDescribeDrivenArchiveJob(namedCredentialName, payload);
            if (!ArchiveService.isJobAccepted(response)) {
                String reason = ArchiveService.getServerMessage(response);
                System.debug(LoggingLevel.ERROR, 'scArch quick schedule rejected for ' + objectName + ' (' + reason + ')');
                throw new AuraHandledException('Quick schedule request failed for ' + objectName + ' (' + reason + ').');
            }
        }
    }

    @AuraEnabled(cacheable=true)
    public static List<ObjectOption> getAllObjectOptions() {
        AccessControl.requireAdmin();
        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        List<ObjectOption> options = new List<ObjectOption>();

        for (Schema.SObjectType sobjectType : globalDescribe.values()) {
            Schema.DescribeSObjectResult describe = sobjectType.getDescribe();
            if (!describe.isQueryable() || describe.isDeprecatedAndHidden() || describe.isCustomSetting()) {
                continue;
            }

            String label = describe.getLabel();
            if (String.isBlank(label) || label.contains('__MISSING LABEL__') || label.contains('not found in section')) {
                label = describe.getName();
            }

            options.add(new ObjectOption(label, describe.getName()));
        }

        options.sort();
        return options;
    }

    @AuraEnabled(cacheable=true)
    public static List<ObjectOption> getObjectFields(String objectName) {
        AccessControl.requireAdmin();
        if (String.isBlank(objectName)) {
            return new List<ObjectOption>();
        }

        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        if (!globalDescribe.containsKey(objectName)) {
            return new List<ObjectOption>();
        }

        Map<String, Schema.SObjectField> fieldMap = globalDescribe.get(objectName).getDescribe().fields.getMap();
        List<ObjectOption> options = new List<ObjectOption>();

        for (Schema.SObjectField field : fieldMap.values()) {
            Schema.DescribeFieldResult fieldDescribe = field.getDescribe();
            if (!fieldDescribe.isAccessible() || fieldDescribe.isDeprecatedAndHidden() || fieldDescribe.getType() == Schema.DisplayType.BASE64) {
                continue;
            }

            String fieldName = fieldDescribe.getName();
            options.add(new ObjectOption(fieldDescribe.getLabel(), fieldName));
        }

        options.sort();
        return options;
    }

    @AuraEnabled(cacheable=true)
    public static List<ObjectOption> getRelatedObjects(String objectName) {
        AccessControl.requireAdmin();
        if (String.isBlank(objectName)) {
            return new List<ObjectOption>();
        }

        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        if (!globalDescribe.containsKey(objectName)) {
            return new List<ObjectOption>();
        }

        Schema.DescribeSObjectResult describe = globalDescribe.get(objectName).getDescribe();
        List<Schema.ChildRelationship> childRelationships = describe.getChildRelationships();
        List<ObjectOption> relatedOptions = new List<ObjectOption>();

        for (Schema.ChildRelationship childRel : childRelationships) {
            if (!childRel.isCascadeDelete()) {
                continue;
            }

            Schema.DescribeSObjectResult childDescribe = childRel.getChildSObject().getDescribe();
            if (!childDescribe.isQueryable() || childDescribe.isDeprecatedAndHidden()) {
                continue;
            }

            String label = childDescribe.getLabel();
            if (String.isBlank(label) || label.contains('__MISSING LABEL__')) {
                label = childDescribe.getName();
            }

            relatedOptions.add(new ObjectOption(label, childDescribe.getName()));
        }

        relatedOptions.sort();
        return relatedOptions;
    }

    @AuraEnabled(cacheable=true)
    public static List<ObjectOption> getRelatedLookupObjects(String objectName) {
        AccessControl.requireAdmin();
        if (String.isBlank(objectName)) {
            return new List<ObjectOption>();
        }

        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        if (!globalDescribe.containsKey(objectName)) {
            return new List<ObjectOption>();
        }

        Schema.DescribeSObjectResult describe = globalDescribe.get(objectName).getDescribe();
        List<Schema.ChildRelationship> childRelationships = describe.getChildRelationships();
        List<ObjectOption> relatedOptions = new List<ObjectOption>();

        for (Schema.ChildRelationship childRel : childRelationships) {
            // lookup relationships typically are not cascade delete
            if (childRel.isCascadeDelete()) {
                continue;
            }

            try {
                Schema.DescribeSObjectResult childDescribe = childRel.getChildSObject().getDescribe();
                if (!childDescribe.isQueryable() || childDescribe.isDeprecatedAndHidden()) {
                    continue;
                }

                String label = childDescribe.getLabel();
                if (String.isBlank(label) || label.contains('__MISSING LABEL__')) {
                    label = childDescribe.getName();
                }

                relatedOptions.add(new ObjectOption(label, childDescribe.getName()));
            } catch (Exception e) {
                // ignore individual child describe failures
            }
        }

        relatedOptions.sort();
        return relatedOptions;
    }


    @TestVisible
    private static String normalizeFieldSelectionValue(Object fieldValue) {
        if (fieldValue == null) {
            return null;
        }

        List<String> values = new List<String>();
        if (fieldValue instanceof String) {
            for (String token : String.valueOf(fieldValue).split(',')) {
                String value = token.trim();
                if (String.isNotBlank(value)) {
                    values.add(value);
                }
            }
        } else if (fieldValue instanceof List<Object>) {
            for (Object item : (List<Object>) fieldValue) {
                if (item != null) {
                    String value = String.valueOf(item).trim();
                    if (String.isNotBlank(value)) {
                        values.add(value);
                    }
                }
            }
        } else {
            String value = String.valueOf(fieldValue).trim();
            if (String.isNotBlank(value)) {
                values.add(value);
            }
        }

        List<String> uniqueValues = new List<String>();
        Set<String> seenValues = new Set<String>();
        for (String value : values) {
            if (seenValues.contains(value)) {
                continue;
            }
            seenValues.add(value);
            uniqueValues.add(value);
        }

        String normalized = String.join(uniqueValues, ',');
        if (normalized.length() > 255) {
            normalized = normalized.substring(0, 255);
            while (normalized.endsWith(',')) {
                normalized = normalized.substring(0, normalized.length() - 1).trim();
            }
        }

        return String.isBlank(normalized) ? null : normalized;
    }

    @TestVisible
    private static String normalizeArchiveFrequency(String frequency) {
        if (String.isBlank(frequency)) {
            return null;
        }

        String normalized = frequency.trim();
        Set<String> validFrequencies = new Set<String>{
            'Daily',
            'Weekly',
            'Monthly',
            '2 Months',
            '3 Months',
            '6 Months',
            'Yearly'
        };

        if (validFrequencies.contains(normalized)) {
            return normalized;
        }

        if (normalized.equalsIgnoreCase('manual')) {
            return 'Daily';
        }

        return normalized;
    }

    @TestVisible
    private static Boolean isSystemField(String fieldName) {
        if (String.isBlank(fieldName)) {
            return true;
        }

        String normalized = fieldName.trim();
        Set<String> systemFields = new Set<String>{
            'Id',
            'IsDeleted',
            'CreatedById',
            'CreatedDate',
            'LastModifiedById',
            'LastModifiedDate',
            'SystemModstamp',
            'OwnerId',
            'LastActivityDate',
            'LastViewedDate',
            'LastReferencedDate'
        };

        return systemFields.contains(normalized) || normalized.startsWith('LastViewed') || normalized.startsWith('LastReferenced') || normalized.startsWith('CreatedBy') || normalized.startsWith('LastModifiedBy') || normalized.startsWith('SystemModstamp');
    }

    @TestVisible
    private static String getRowKey(Object rawId, String objectName) {
        if (rawId != null && String.valueOf(rawId) != '') {
            return String.valueOf(rawId);
        }
        Long timestamp = System.now().getTime();
        return (String.isNotBlank(objectName) ? objectName + '_' : '') + String.valueOf(timestamp);
    }

    @TestVisible
    private static String extractRowKeyFromName(String configName) {
        if (String.isBlank(configName)) {
            return null;
        }

        List<String> tokens = configName.split('_');
        if (tokens.size() < 2) {
            return null;
        }

        String possibleKey = tokens[tokens.size() - 1];
        if (possibleKey == 'Parent' || possibleKey == 'Child') {
            possibleKey = tokens[tokens.size() - 2];
        }

        if (String.isBlank(possibleKey) || possibleKey == 'Parent' || possibleKey == 'Child') {
            return null;
        }

        return possibleKey;
    }

    @TestVisible
    private static Map<String, Object> buildObjectEntry(Archive_Configuration__c config, Map<String, List<String>> childNamesByRowKey) {
        String rowKey = extractRowKeyFromName(config.Name);
        if (String.isBlank(rowKey)) {
            rowKey = String.valueOf(config.Id);
        }

        Map<String, Object> entry = new Map<String, Object>();
        entry.put('id', rowKey);
        // Include the actual Salesforce record Id so the client can update the persisted record
        entry.put('recordId', String.valueOf(config.Id));
        entry.put('objectName', config.Object_Name__c);
        entry.put('frequency', config.Archive_Frequency__c);
        entry.put('fieldSetName', config.Field_Set_Name__c);
        entry.put('status', String.isBlank(String.valueOf(config.Status__c)) ? 'Active' : String.valueOf(config.Status__c));
        entry.put('isParent', config.Is_Parent__c == true);
        entry.put('archiveChildren', config.Archive_Children__c == true);
        entry.put('hasDocuments', config.Has_Documents__c == true);
        entry.put('firstArchiveDate', config.First_Archive_Date__c);
        entry.put('lastArchiveDate', config.Last_Archive_Date__c);
        entry.put('selectedRelatedObjects', childNamesByRowKey.containsKey(rowKey)
            ? childNamesByRowKey.get(rowKey)
            : new List<String>());
        // Include persisted master/lookup related object lists (split CSV into list)
        List<String> masterList = new List<String>();
        if (config.Master_Related_Objects__c != null) {
            for (String t : String.valueOf(config.Master_Related_Objects__c).split(',')) {
                String v = t != null ? t.trim() : null;
                if (String.isNotBlank(v)) masterList.add(v);
            }
        }
        List<String> lookupList = new List<String>();
        if (config.Lookup_Related_Objects__c != null) {
            for (String t : String.valueOf(config.Lookup_Related_Objects__c).split(',')) {
                String v = t != null ? t.trim() : null;
                if (String.isNotBlank(v)) lookupList.add(v);
            }
        }
        entry.put('masterRelatedObjects', masterList);
        entry.put('lookupRelatedObjects', lookupList);

        return entry;
    }

    @AuraEnabled
    public static Map<String, Object> getAdminConfiguration() {
        AccessControl.requireAdmin();
        Map<String, Object> result = new Map<String, Object>();

        try {
            Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');

            if (mainSetting == null) {
                result.put('clientId', null);
                result.put('clientSecret', null);
                result.put('hasClientSecret', false);
                result.put('clientName', null);
                result.put('productKey', null);
                result.put('registrationStatus', null);
                result.put('subscriptionExpiry', null);
                result.put('objectEntries', new List<Object>());
                return result;
            }

            result.put('clientId', mainSetting.get('Client_ID__c'));
            // Never send stored secrets to the browser; the UI only needs to know one is saved.
            result.put('clientSecret', null);
            result.put('hasClientSecret', String.isNotBlank(mainSetting.Client_Secret__c));
            result.put('clientName', mainSetting.get('Client_Name__c'));
            result.put('productKey', mainSetting.Product_Key__c);
            result.put('registrationStatus', mainSetting.Registration_Status__c);
            result.put('subscriptionExpiry', mainSetting.Subscription_Expiry__c);
            result.put('databaseHost', mainSetting.DB_Host__c);
            result.put('databasePort', mainSetting.DB_Port__c);
            result.put('databaseName', mainSetting.DB_Name__c);
            result.put('databaseUser', mainSetting.DB_User__c);

                List<Archive_Configuration__c> archiveConfigs = [
                SELECT Id, Name, Object_Name__c, Parent_Object__c, Archive_Frequency__c, Field_Set_Name__c,
                    Is_Parent__c, Archive_Children__c, Has_Documents__c, First_Archive_Date__c, Last_Archive_Date__c,
                    Status__c, Master_Related_Objects__c, Lookup_Related_Objects__c
                FROM Archive_Configuration__c
                WITH USER_MODE ORDER BY Object_Name__c
            ];

            Map<String, List<String>> childNamesByRowKey = new Map<String, List<String>>();
            for (Archive_Configuration__c config : archiveConfigs) {
                if (config.Is_Parent__c != true && String.isNotBlank(config.Parent_Object__c)) {
                    String parentRowKey = extractRowKeyFromName(config.Name);
                    if (String.isBlank(parentRowKey)) {
                        parentRowKey = config.Parent_Object__c + '_' + String.valueOf(config.Id);
                    }
                    if (!childNamesByRowKey.containsKey(parentRowKey)) {
                        childNamesByRowKey.put(parentRowKey, new List<String>());
                    }
                    childNamesByRowKey.get(parentRowKey).add(config.Object_Name__c);
                }
            }

            List<Object> objectEntries = new List<Object>();
            for (Archive_Configuration__c config : archiveConfigs) {
                if (config.Is_Parent__c == true) {
                    objectEntries.add(buildObjectEntry(config, childNamesByRowKey));
                }
            }

            result.put('objectEntries', objectEntries);

        } catch (Exception e) {
            System.debug('Error fetching admin configuration: ' + e.getMessage());
            result.put('error', e.getMessage());
        }

        return result;
    }

    @AuraEnabled
    public static Boolean saveQuickSchedule(String configJson) {
        AccessControl.requireAdmin();
        try {
            Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(configJson);
            List<Object> configuredObjects = config.get('objectEntries') instanceof List<Object>
                ? (List<Object>) config.get('objectEntries')
                : null;

            if (configuredObjects == null || configuredObjects.isEmpty()) {
                throw new AuraHandledException('At least one object is required for a quick schedule.');
            }

            Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');
            if (mainSetting == null) {
                throw new AuraHandledException('Registration settings must be configured before creating a quick schedule.');
            }

            if (String.isBlank(mainSetting.Registered_User_Id__c) || String.isBlank(mainSetting.Registered_Password__c)) {
                throw new AuraHandledException('Registration credentials are required before creating a quick schedule.');
            }

            Set<String> objectNames = new Set<String>();
            for (Object obj : configuredObjects) {
                Map<String, Object> objConfig = (Map<String, Object>) obj;
                String objectName = (String) objConfig.get('objectName');
                if (String.isNotBlank(objectName)) {
                    objectNames.add(objectName);
                }
            }

            Map<String, Archive_Configuration__c> existingConfigByObject = new Map<String, Archive_Configuration__c>();
            if (!objectNames.isEmpty()) {
                for (Archive_Configuration__c existingConfig : [
                    SELECT Id, Name, Object_Name__c, Parent_Object__c, Archive_Frequency__c, Archive_Children__c, Has_Documents__c,
                        First_Archive_Date__c, Last_Archive_Date__c, Master_Related_Objects__c, Lookup_Related_Objects__c,
                        Is_Parent__c, Status__c
                    FROM Archive_Configuration__c
                    WHERE Object_Name__c IN :objectNames
                    WITH USER_MODE ORDER BY Is_Parent__c DESC, LastModifiedDate DESC
                ]) {
                    if (!existingConfigByObject.containsKey(existingConfig.Object_Name__c)) {
                        existingConfigByObject.put(existingConfig.Object_Name__c, existingConfig);
                    }
                }
            }

            List<Archive_Configuration__c> toUpsert = new List<Archive_Configuration__c>();
            List<Archive_Configuration__c> childConfigsToDelete = new List<Archive_Configuration__c>();
            List<Archive_Configuration__c> childConfigsToInsert = new List<Archive_Configuration__c>();
            for (Object obj : configuredObjects) {
                Map<String, Object> objConfig = (Map<String, Object>) obj;
                String objectName = (String) objConfig.get('objectName');
                String rawFrequency = (String) objConfig.get('frequency');
                String frequency = normalizeArchiveFrequency(rawFrequency);
                Object firstArchiveDateObj = objConfig.get('firstArchiveDate');
                Object lastArchiveDateObj = objConfig.get('lastArchiveDate');
                Boolean archiveChildren = objConfig.containsKey('archiveChildren') ? Boolean.valueOf(objConfig.get('archiveChildren')) : false;

                if (String.isBlank(objectName) || String.isBlank(frequency)) {
                    continue;
                }

                Date firstArchiveDateValue = parseDateValue(firstArchiveDateObj, null);
                DateTime lastArchiveDateValue = null;
                if (lastArchiveDateObj instanceof DateTime) {
                    lastArchiveDateValue = (DateTime) lastArchiveDateObj;
                } else if (lastArchiveDateObj instanceof Date) {
                    lastArchiveDateValue = DateTime.newInstance((Date) lastArchiveDateObj, Time.newInstance(0, 0, 0, 0));
                } else if (lastArchiveDateObj instanceof String && !String.isBlank((String) lastArchiveDateObj)) {
                    try {
                        Date parsedDate = Date.valueOf((String) lastArchiveDateObj);
                        lastArchiveDateValue = DateTime.newInstance(parsedDate, Time.newInstance(0, 0, 0, 0));
                    } catch (Exception e) {
                        try {
                            lastArchiveDateValue = DateTime.parse((String) lastArchiveDateObj);
                        } catch (Exception e2) {
                        }
                    }
                }

                Archive_Configuration__c existingConfig = existingConfigByObject.get(objectName);
                Archive_Configuration__c parentSetting = existingConfig != null ? existingConfig : new Archive_Configuration__c();
                parentSetting.Object_Name__c = objectName;
                parentSetting.Archive_Frequency__c = frequency;
                parentSetting.Is_Parent__c = true;
                parentSetting.Status__c = 'Active';
                parentSetting.Archive_Children__c = archiveChildren == true;
                parentSetting.Has_Documents__c = false;
                parentSetting.put('First_Archive_Date__c', firstArchiveDateValue);
                parentSetting.put('Last_Archive_Date__c', lastArchiveDateValue);
                parentSetting.Parent_Object__c = null;
                parentSetting.Name = existingConfig != null && existingConfig.Is_Parent__c == true ? existingConfig.Name : objectName + '_' + getRowKey(objConfig.get('id'), objectName) + '_Parent';

                List<String> masterList = new List<String>();
                if (objConfig.containsKey('masterRelatedObjects') && objConfig.get('masterRelatedObjects') instanceof List<Object>) {
                    for (Object o : (List<Object>) objConfig.get('masterRelatedObjects')) {
                        if (o != null) masterList.add(String.valueOf(o));
                    }
                }
                List<String> lookupList = new List<String>();
                if (objConfig.containsKey('lookupRelatedObjects') && objConfig.get('lookupRelatedObjects') instanceof List<Object>) {
                    for (Object o : (List<Object>) objConfig.get('lookupRelatedObjects')) {
                        if (o != null) lookupList.add(String.valueOf(o));
                    }
                }
                if (!masterList.isEmpty()) {
                    parentSetting.put('Master_Related_Objects__c', String.join(masterList, ','));
                } else {
                    parentSetting.put('Master_Related_Objects__c', null);
                }
                if (!lookupList.isEmpty()) {
                    parentSetting.put('Lookup_Related_Objects__c', String.join(lookupList, ','));
                } else {
                    parentSetting.put('Lookup_Related_Objects__c', null);
                }
                toUpsert.add(parentSetting);

                if (existingConfig != null && existingConfig.Is_Parent__c == true) {
                    childConfigsToDelete.addAll([
                        SELECT Id, Name, Object_Name__c, Parent_Object__c
                        FROM Archive_Configuration__c
                        WHERE Parent_Object__c = :objectName WITH USER_MODE
                    ]);
                }

                Set<String> combinedChildNames = new Set<String>();
                if (objConfig.containsKey('selectedRelatedObjects') && objConfig.get('selectedRelatedObjects') instanceof List<Object>) {
                    for (Object relatedObj : (List<Object>) objConfig.get('selectedRelatedObjects')) {
                        if (relatedObj != null) combinedChildNames.add(String.valueOf(relatedObj));
                    }
                }
                if (!masterList.isEmpty()) {
                    for (String relatedObj : masterList) {
                        if (String.isNotBlank(relatedObj)) combinedChildNames.add(relatedObj);
                    }
                }
                if (!lookupList.isEmpty()) {
                    for (String relatedObj : lookupList) {
                        if (String.isNotBlank(relatedObj)) combinedChildNames.add(relatedObj);
                    }
                }

                if (!combinedChildNames.isEmpty()) {
                    String rowKey = getRowKey(objConfig.get('id'), objectName);
                    for (String relatedObjectName : combinedChildNames) {
                        Archive_Configuration__c childSetting = new Archive_Configuration__c();
                        childSetting.Name = objectName + '_' + relatedObjectName + '_' + rowKey + '_Child';
                        childSetting.Object_Name__c = relatedObjectName;
                        childSetting.Archive_Frequency__c = frequency;
                        childSetting.Is_Parent__c = false;
                        childSetting.Status__c = 'Active';
                        childSetting.Archive_Children__c = false;
                        childSetting.Has_Documents__c = false;
                        childSetting.put('First_Archive_Date__c', firstArchiveDateValue);
                        childSetting.put('Last_Archive_Date__c', lastArchiveDateValue);
                        childSetting.Has_Child_Records__c = false;
                        childSetting.Parent_Object__c = objectName;
                        childConfigsToInsert.add(childSetting);
                    }
                }
            }

            if (!toUpsert.isEmpty()) {
                upsert as user toUpsert;
            }
            if (!childConfigsToDelete.isEmpty()) {
                delete as user childConfigsToDelete;
            }
            if (!childConfigsToInsert.isEmpty()) {
                insert as user childConfigsToInsert;
            }

            if (!Test.isRunningTest()
                && String.isNotBlank(mainSetting.Registered_User_Id__c)
                && String.isNotBlank(mainSetting.Registered_Password__c)) {
                triggerQuickScheduleJobsFuture(ArchiveService.getDefaultNamedCredential(), configJson);
            }

            return true;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Failed to submit quick schedule: ' + e.getMessage());
            throw new AuraHandledException('Failed to submit quick schedule: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static Boolean saveObjectDetailConfiguration(String configJson) {
        AccessControl.requireAdmin();
        try {
            Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(configJson);

            Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');
            if (mainSetting == null) {
                mainSetting = new Admin_Config__c(Name = 'Default');
            }

            String clientId = config.containsKey('clientId') ? (String) config.get('clientId') : null;
            String clientSecret = config.containsKey('clientSecret') ? (String) config.get('clientSecret') : null;
            String clientNameValue = config.containsKey('clientName') ? (String) config.get('clientName') : null;
            // The Admin Center sends dbHost/dbPort/dbName/dbUser; older callers send databaseHost/...
            String dbHostValue = firstValue(config, 'databaseHost', 'dbHost');
            String dbPortValue = firstValue(config, 'databasePort', 'dbPort');
            String dbNameValue = firstValue(config, 'databaseName', 'dbName');
            String dbUserValue = firstValue(config, 'databaseUser', 'dbUser');

            if (String.isNotBlank(clientId)) {
                mainSetting.put('Client_ID__c', clientId);
            }
            if (String.isNotBlank(clientNameValue)) {
                mainSetting.put('Client_Name__c', clientNameValue);
            }
            if (String.isNotBlank(dbHostValue)) {
                mainSetting.DB_Host__c = dbHostValue;
            }
            if (String.isNotBlank(dbPortValue)) {
                mainSetting.DB_Port__c = dbPortValue;
            }
            if (String.isNotBlank(dbNameValue)) {
                mainSetting.DB_Name__c = dbNameValue;
            }
            if (String.isNotBlank(dbUserValue)) {
                mainSetting.DB_User__c = dbUserValue;
            }

            // Each secret has its own field; blank input keeps the saved value.
            if (String.isNotBlank(clientSecret)) {
                mainSetting.Client_Secret__c = clientSecret;
            }

            upsert mainSetting;

            List<Archive_Configuration__c> objectSettingsToUpsert = new List<Archive_Configuration__c>();
            List<Archive_Configuration__c> childSettingsToInsert = new List<Archive_Configuration__c>();

            Object configuredObjectsRaw = config.get('objectConfigurations');
            if (configuredObjectsRaw == null) {
                configuredObjectsRaw = config.get('objectEntries');
            }

            List<Object> configuredObjects = configuredObjectsRaw instanceof List<Object>
                ? (List<Object>) configuredObjectsRaw
                : null;

            if (configuredObjects != null) {
                for (Object obj : configuredObjects) {
                    Map<String, Object> objConfig = (Map<String, Object>) obj;
                    Boolean isExisting = objConfig.containsKey('isExisting') ? Boolean.valueOf(objConfig.get('isExisting')) : false;
                    if (isExisting) {
                        continue;
                    }

                    String objectName = (String) objConfig.get('objectName');
                    if (String.isBlank(objectName)) {
                        continue;
                    }

                    Boolean isParent = (Boolean) objConfig.get('isParent');
                    Boolean archiveChildren = (Boolean) objConfig.get('archiveChildren');
                    Boolean hasDocuments = (Boolean) objConfig.get('hasDocuments');
                    String rawFrequency = (String) objConfig.get('frequency');
                    String frequency = normalizeArchiveFrequency(rawFrequency);

                    List<Archive_Configuration__c> existingObjectRows = [
                        SELECT Id, Name, Object_Name__c, Parent_Object__c, Is_Parent__c, Status__c
                        FROM Archive_Configuration__c
                        WHERE Object_Name__c = :objectName
                        WITH USER_MODE ORDER BY Is_Parent__c DESC, LastModifiedDate DESC
                        LIMIT 1
                    ];
                    Archive_Configuration__c existingObjectRow = !existingObjectRows.isEmpty() ? existingObjectRows[0] : null;
                    String fieldSetName = normalizeFieldSelectionValue(objConfig.get('fieldSetName'));
                    Object firstArchiveDateObj = objConfig.get('firstArchiveDate');
                    Object lastArchiveDateObj = objConfig.get('lastArchiveDate');
                    List<Object> selectedRelatedObjects = objConfig.get('selectedRelatedObjects') instanceof List<Object>
                        ? (List<Object>) objConfig.get('selectedRelatedObjects')
                        : null;
                    // Support master/lookup related objects supplied by the UI
                    List<Object> masterRelated = objConfig.get('masterRelatedObjects') instanceof List<Object>
                        ? (List<Object>) objConfig.get('masterRelatedObjects')
                        : null;
                    List<Object> lookupRelated = objConfig.get('lookupRelatedObjects') instanceof List<Object>
                        ? (List<Object>) objConfig.get('lookupRelatedObjects')
                        : null;
                    String rowKey = getRowKey(objConfig.get('id'), objectName);

                    Date firstArchiveDateValue = null;
                    if (firstArchiveDateObj instanceof Date) {
                        firstArchiveDateValue = (Date) firstArchiveDateObj;
                    } else if (firstArchiveDateObj instanceof DateTime) {
                        firstArchiveDateValue = ((DateTime) firstArchiveDateObj).date();
                    } else if (firstArchiveDateObj instanceof String && !String.isBlank((String) firstArchiveDateObj)) {
                        try {
                            firstArchiveDateValue = Date.valueOf((String) firstArchiveDateObj);
                        } catch (Exception e) {
                            try {
                                firstArchiveDateValue = DateTime.parse((String) firstArchiveDateObj).date();
                            } catch (Exception e2) {
                            }
                        }
                    }

                    DateTime lastArchiveDateValue = null;
                    if (lastArchiveDateObj instanceof DateTime) {
                        lastArchiveDateValue = (DateTime) lastArchiveDateObj;
                    } else if (lastArchiveDateObj instanceof Date) {
                        lastArchiveDateValue = DateTime.newInstance((Date) lastArchiveDateObj, Time.newInstance(0, 0, 0, 0));
                    } else if (lastArchiveDateObj instanceof String && !String.isBlank((String) lastArchiveDateObj)) {
                        try {
                            Date parsedDate = Date.valueOf((String) lastArchiveDateObj);
                            lastArchiveDateValue = DateTime.newInstance(parsedDate, Time.newInstance(0, 0, 0, 0));
                        } catch (Exception e) {
                            try {
                                lastArchiveDateValue = DateTime.parse((String) lastArchiveDateObj);
                            } catch (Exception e2) {
                            }
                        }
                    }

                    Archive_Configuration__c parentSetting = existingObjectRow != null ? existingObjectRow : new Archive_Configuration__c();
                    parentSetting.Name = existingObjectRow != null && existingObjectRow.Is_Parent__c == true ? existingObjectRow.Name : objectName + '_' + rowKey + '_Parent';
                    parentSetting.Object_Name__c = objectName;
                    parentSetting.Archive_Frequency__c = frequency;
                    parentSetting.Field_Set_Name__c = fieldSetName;
                    parentSetting.Is_Parent__c = true;
                    parentSetting.Status__c = 'Active';
                    parentSetting.Archive_Children__c = archiveChildren;
                    parentSetting.Has_Documents__c = hasDocuments == true;
                    parentSetting.put('First_Archive_Date__c', firstArchiveDateValue);
                    parentSetting.put('Last_Archive_Date__c', lastArchiveDateValue);
                    parentSetting.Parent_Object__c = null;
                    // Determine whether any child objects were selected across all selection lists
                    Boolean hasChildRecords = (selectedRelatedObjects != null && !selectedRelatedObjects.isEmpty())
                        || (masterRelated != null && !masterRelated.isEmpty())
                        || (lookupRelated != null && !lookupRelated.isEmpty());
                    parentSetting.Has_Child_Records__c = hasChildRecords;
                    // Persist master/lookup lists on parent record for UI persistence
                    if (masterRelated != null && !masterRelated.isEmpty()) {
                        List<String> masterStrings = new List<String>();
                        for (Object m : masterRelated) { if (m != null) masterStrings.add(String.valueOf(m)); }
                        parentSetting.put('Master_Related_Objects__c', String.join(masterStrings, ','));
                    }
                    if (lookupRelated != null && !lookupRelated.isEmpty()) {
                        List<String> lookupStrings = new List<String>();
                        for (Object l : lookupRelated) { if (l != null) lookupStrings.add(String.valueOf(l)); }
                        parentSetting.put('Lookup_Related_Objects__c', String.join(lookupStrings, ','));
                    }
                    objectSettingsToUpsert.add(parentSetting);

                    // Create child configs for any selected related objects, master-related and lookup-related
                    Set<String> combinedChildNames = new Set<String>();
                    if (selectedRelatedObjects != null) {
                        for (Object relatedObj : selectedRelatedObjects) {
                            if (relatedObj != null) combinedChildNames.add(String.valueOf(relatedObj));
                        }
                    }
                    if (masterRelated != null) {
                        for (Object relatedObj : masterRelated) {
                            if (relatedObj != null) combinedChildNames.add(String.valueOf(relatedObj));
                        }
                    }
                    if (lookupRelated != null) {
                        for (Object relatedObj : lookupRelated) {
                            if (relatedObj != null) combinedChildNames.add(String.valueOf(relatedObj));
                        }
                    }

                    if (!combinedChildNames.isEmpty()) {
                        for (String relatedObjectName : combinedChildNames) {
                            Archive_Configuration__c childSetting = new Archive_Configuration__c();
                            childSetting.Name = objectName + '_' + relatedObjectName + '_' + rowKey + '_Child';
                            childSetting.Object_Name__c = relatedObjectName;
                            childSetting.Archive_Frequency__c = frequency;
                            childSetting.Field_Set_Name__c = fieldSetName;
                            childSetting.Is_Parent__c = false;
                            childSetting.Status__c = 'Active';
                            childSetting.Archive_Children__c = false;
                            childSetting.Has_Documents__c = hasDocuments == true;
                            childSetting.put('First_Archive_Date__c', firstArchiveDateValue);
                            childSetting.put('Last_Archive_Date__c', lastArchiveDateValue);
                            childSetting.Has_Child_Records__c = false;
                            childSetting.Parent_Object__c = objectName;
                            childSettingsToInsert.add(childSetting);
                        }
                    }
                }
            }

            if (!objectSettingsToUpsert.isEmpty()) {
                upsert as user objectSettingsToUpsert;

                Admin_Config__c mainConfig = Admin_Config__c.getInstance('Default');
                String namedCredentialName = ArchiveService.getDefaultNamedCredential();
                if (!Test.isRunningTest()
                    && String.isNotBlank(namedCredentialName)
                    && mainConfig != null
                    && String.isNotBlank(mainConfig.Registered_User_Id__c)
                    && String.isNotBlank(mainConfig.Registered_Password__c)) {
                    List<String> parentConfigNames = new List<String>();
                    for (Archive_Configuration__c configRecord : objectSettingsToUpsert) {
                        if (configRecord.Is_Parent__c == true) {
                            parentConfigNames.add(configRecord.Name);
                        }
                    }

                    if (!parentConfigNames.isEmpty()) {
                        triggerArchiveJobsFuture(namedCredentialName, parentConfigNames);
                    }
                }
            }

            if (!childSettingsToInsert.isEmpty()) {
                insert as user childSettingsToInsert;
            }

            return true;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Failed to save configuration: ' + e.getMessage());
            throw new AuraHandledException('Failed to save configuration: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static Boolean saveAdminConfiguration(String configJson) {
        AccessControl.requireAdmin();
        return saveObjectDetailConfiguration(configJson);
    }

    // The archive job on the server belongs to the parent configuration. For a child
    // configuration, return its parent's name so the parent's job is re-sent.
    @TestVisible
    private static String getParentConfigName(Archive_Configuration__c config) {
        if (config.Is_Parent__c == true) {
            return config.Name;
        }
        if (String.isBlank(config.Parent_Object__c)) {
            return null;
        }
        List<Archive_Configuration__c> parents = [
            SELECT Name FROM Archive_Configuration__c
            WHERE Object_Name__c = :config.Parent_Object__c AND Is_Parent__c = true
            WITH USER_MODE
            ORDER BY LastModifiedDate DESC
            LIMIT 1
        ];
        return parents.isEmpty() ? null : parents[0].Name;
    }

    @AuraEnabled
    public static Boolean updateArchiveConfiguration(Id configId, String configJson) {
        AccessControl.requireAdmin();
        if (configId == null || String.isBlank(configJson)) {
            throw new AuraHandledException('A valid configuration id and payload are required.');
        }

        try {
            Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(configJson);
            Archive_Configuration__c existingConfig = [
                SELECT Id, Name, Object_Name__c, Parent_Object__c, Field_Set_Name__c, Archive_Frequency__c,
                    Is_Parent__c, Archive_Children__c, Has_Documents__c, First_Archive_Date__c, Last_Archive_Date__c
                FROM Archive_Configuration__c
                WHERE Id = :configId
                WITH USER_MODE LIMIT 1
            ];

            if (existingConfig == null) {
                throw new AuraHandledException('Schedule configuration not found.');
            }

            String objectName = (String) config.get('objectName');
            if (String.isBlank(objectName)) {
                objectName = existingConfig.Object_Name__c;
            }

            existingConfig.Object_Name__c = objectName;
            existingConfig.Archive_Frequency__c = (String) config.get('frequency');
            existingConfig.Field_Set_Name__c = normalizeFieldSelectionValue(config.get('fieldSetName'));
            existingConfig.Is_Parent__c = config.containsKey('isParent') ? Boolean.valueOf(config.get('isParent')) : existingConfig.Is_Parent__c;
            existingConfig.Status__c = config.containsKey('status') && String.isNotBlank(String.valueOf(config.get('status'))) ? String.valueOf(config.get('status')) : 'Active';
            existingConfig.Archive_Children__c = config.containsKey('archiveChildren') ? Boolean.valueOf(config.get('archiveChildren')) : existingConfig.Archive_Children__c;
            existingConfig.Has_Documents__c = config.containsKey('hasDocuments') ? Boolean.valueOf(config.get('hasDocuments')) : existingConfig.Has_Documents__c;

            // Persist master/lookup related objects if provided in payload
            List<String> masterRelatedObjects = new List<String>();
            if (config.containsKey('masterRelatedObjects') && config.get('masterRelatedObjects') instanceof List<Object>) {
                for (Object o : (List<Object>) config.get('masterRelatedObjects')) {
                    if (o != null) masterRelatedObjects.add(String.valueOf(o));
                }
            }
            List<String> lookupRelatedObjects = new List<String>();
            if (config.containsKey('lookupRelatedObjects') && config.get('lookupRelatedObjects') instanceof List<Object>) {
                for (Object o : (List<Object>) config.get('lookupRelatedObjects')) {
                    if (o != null) lookupRelatedObjects.add(String.valueOf(o));
                }
            }
            if (!masterRelatedObjects.isEmpty()) existingConfig.put('Master_Related_Objects__c', String.join(masterRelatedObjects, ','));
            if (!lookupRelatedObjects.isEmpty()) existingConfig.put('Lookup_Related_Objects__c', String.join(lookupRelatedObjects, ','));

            Object firstArchiveDateObj = config.get('firstArchiveDate');
            Object lastArchiveDateObj = config.get('lastArchiveDate');
            existingConfig.First_Archive_Date__c = parseDateValue(firstArchiveDateObj, existingConfig.First_Archive_Date__c);
            existingConfig.Last_Archive_Date__c = parseLastArchiveDateValue(lastArchiveDateObj, existingConfig.Last_Archive_Date__c);

            update as user existingConfig;


            List<Object> selectedRelatedObjects = config.get('selectedRelatedObjects') instanceof List<Object>
                ? (List<Object>) config.get('selectedRelatedObjects')
                : new List<Object>();
            List<Object> masterRelated = config.get('masterRelatedObjects') instanceof List<Object>
                ? (List<Object>) config.get('masterRelatedObjects')
                : new List<Object>();
            List<Object> lookupRelated = config.get('lookupRelatedObjects') instanceof List<Object>
                ? (List<Object>) config.get('lookupRelatedObjects')
                : new List<Object>();

            if (existingConfig.Is_Parent__c == true) {
                List<Archive_Configuration__c> childConfigs = [
                    SELECT Id, Object_Name__c, Parent_Object__c, Archive_Frequency__c, Field_Set_Name__c,
                        Is_Parent__c, Archive_Children__c, Has_Documents__c, First_Archive_Date__c, Last_Archive_Date__c
                    FROM Archive_Configuration__c
                    WHERE Parent_Object__c = :existingConfig.Object_Name__c WITH USER_MODE
                ];

                Set<String> selectedSet = new Set<String>();
                for (Object relatedObj : selectedRelatedObjects) {
                    String value = String.valueOf(relatedObj).trim();
                    if (String.isNotBlank(value)) selectedSet.add(value);
                }
                for (Object relatedObj : masterRelated) {
                    String value = String.valueOf(relatedObj).trim();
                    if (String.isNotBlank(value)) selectedSet.add(value);
                }
                for (Object relatedObj : lookupRelated) {
                    String value = String.valueOf(relatedObj).trim();
                    if (String.isNotBlank(value)) selectedSet.add(value);
                }

                List<Archive_Configuration__c> childUpdates = new List<Archive_Configuration__c>();
                for (Archive_Configuration__c child : childConfigs) {
                    if (!selectedSet.contains(child.Object_Name__c)) {
                        childUpdates.add(child);
                    }
                }

                if (!childUpdates.isEmpty()) {
                    delete as user childUpdates;
                }

                for (String relatedObjectName : selectedSet) {
                    if (String.isBlank(relatedObjectName)) {
                        continue;
                    }
                    if ([SELECT COUNT() FROM Archive_Configuration__c WHERE Parent_Object__c = :existingConfig.Object_Name__c AND Object_Name__c = :relatedObjectName WITH USER_MODE LIMIT 1] == 0) {
                        Archive_Configuration__c child = new Archive_Configuration__c();
                        child.Name = existingConfig.Object_Name__c + '_' + relatedObjectName + '_' + String.valueOf(System.now().getTime()) + '_Child';
                        child.Object_Name__c = relatedObjectName;
                        child.Parent_Object__c = existingConfig.Object_Name__c;
                        child.Archive_Frequency__c = existingConfig.Archive_Frequency__c;
                        child.Field_Set_Name__c = existingConfig.Field_Set_Name__c;
                        child.Is_Parent__c = false;
                        child.Status__c = existingConfig.Status__c != null ? existingConfig.Status__c : 'Active';
                        child.Archive_Children__c = false;
                        child.Has_Documents__c = existingConfig.Has_Documents__c;
                        child.First_Archive_Date__c = existingConfig.First_Archive_Date__c;
                        child.Last_Archive_Date__c = existingConfig.Last_Archive_Date__c;
                        insert as user child;
                    }
                }
            }

            // Tell the scArch server about the change: send the same create-job request as when
            // scheduling. The server (FastAPI/Odoo) matches the existing job by object name.
            // Sent asynchronously because a callout can't follow the DML above.
            String parentConfigName = getParentConfigName(existingConfig);
            if (String.isNotBlank(parentConfigName)) {
                triggerArchiveJobsFuture(ArchiveService.getDefaultNamedCredential(), new List<String>{ parentConfigName });
            }

            return true;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Failed to update schedule configuration: ' + e.getMessage());
            throw new AuraHandledException('Failed to update schedule configuration: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static Boolean deleteArchiveConfiguration(Id configId) {
        AccessControl.requireAdmin();
        if (configId == null) {
            throw new AuraHandledException('A valid configuration id is required.');
        }

        try {
            Archive_Configuration__c configToDelete = [
                SELECT Id, Object_Name__c, Is_Parent__c
                FROM Archive_Configuration__c
                WHERE Id = :configId
                WITH USER_MODE LIMIT 1
            ];

            List<Archive_Configuration__c> deleteList = new List<Archive_Configuration__c>();
            deleteList.add(configToDelete);

            if (configToDelete.Is_Parent__c == true) {
                List<Archive_Configuration__c> childConfigs = [
                    SELECT Id
                    FROM Archive_Configuration__c
                    WHERE Parent_Object__c = :configToDelete.Object_Name__c WITH USER_MODE
                ];
                if (!childConfigs.isEmpty()) {
                    deleteList.addAll(childConfigs);
                }
            }

            delete as user deleteList;
            return true;
        } catch (Exception e) {
            throw new AuraHandledException('Failed to delete schedule configuration: ' + e.getMessage());
        }
    }

    @TestVisible
    private static Date parseDateValue(Object input, Date fallback) {
        if (input == null) {
            return fallback;
        }

        if (input instanceof Date) {
            return (Date) input;
        }
        if (input instanceof DateTime) {
            return ((DateTime) input).date();
        }
        if (input instanceof String && String.isNotBlank((String) input)) {
            try {
                return Date.valueOf((String) input);
            } catch (Exception e) {
                try {
                    return DateTime.parse((String) input).date();
                } catch (Exception e2) {
                    return fallback;
                }
            }
        }
        return fallback;
    }

    @TestVisible
    private static DateTime parseLastArchiveDateValue(Object input, DateTime fallback) {
        if (input == null) {
            return fallback;
        }

        if (input instanceof DateTime) {
            return (DateTime) input;
        }
        if (input instanceof Date) {
            return DateTime.newInstance((Date) input, Time.newInstance(0, 0, 0, 0));
        }
        if (input instanceof String && String.isNotBlank((String) input)) {
            try {
                return DateTime.newInstance(Date.valueOf((String) input), Time.newInstance(0, 0, 0, 0));
            } catch (Exception e) {
                try {
                    return DateTime.parse((String) input);
                } catch (Exception e2) {
                    return fallback;
                }
            }
        }
        return fallback;
    }

    @AuraEnabled(cacheable=true)
    public static Map<String, Object> getCompanyInformation() {
        AccessControl.requireAdmin();
        Map<String, Object> result = new Map<String, Object>();

        try {
            Organization org = [SELECT Id, Name, IsSandbox, InstanceName, Country, City, State, PostalCode, Phone, Fax, LanguageLocaleKey, TimeZoneSidKey, CreatedDate FROM Organization LIMIT 1];

            result.put('orgId', org.Id);
            result.put('orgName', org.Name);
            result.put('isProd', !org.IsSandbox);
            result.put('instanceName', org.InstanceName);
            result.put('country', org.Country);
            result.put('state', org.State);
            result.put('city', org.City);
            result.put('postalCode', org.PostalCode);
            result.put('phone', org.Phone);
            result.put('fax', org.Fax);
            result.put('language', org.LanguageLocaleKey);
            result.put('timeZone', org.TimeZoneSidKey);
            result.put('createdDate', org.CreatedDate);

            User currentUser = [SELECT Id, FirstName, LastName, Email FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];

            result.put('firstName', currentUser.FirstName);
            result.put('lastName', currentUser.LastName);
            result.put('email', currentUser.Email);

        } catch (Exception e) {
            System.debug('Error fetching company information: ' + e.getMessage());
            result.put('error', e.getMessage());
        }

        return result;
    }

    /**
     * Registers the org with the scArch server (POST /init/scArchRegistration).
     *
     * dataHosted follows the server API:
     *   true  = customer-managed database; archiveStorageJson must describe it
     *   false = scArch-managed database; no archiveStorage is sent
     *
     * The customer's database password is sent to the server only. It is never
     * stored in Salesforce; the non-secret connection details are kept for display.
     */
    @AuraEnabled
    public static Map<String, Object> registerOrg(
        String firstName,
        String lastName,
        String email,
        Boolean dataHosted,
        String companyName,
        String companyTimeZone,
        String archiveStorageJson
    ) {
        AccessControl.requireAdmin();
        Map<String, Object> archiveStorage = dataHosted == true ? buildArchiveStorage(archiveStorageJson) : null;
        try {
            Organization org = [SELECT Id, IsSandbox, Name FROM Organization LIMIT 1];
            Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');
            String namedCredential = ArchiveService.getDefaultNamedCredential();

            if (String.isBlank(namedCredential)) {
                throw new AuraHandledException('Named Credential must be configured before registration.');
            }

            Map<String, Object> payload = new Map<String, Object>{
                'orgId' => org.Id,
                'isProd' => !org.IsSandbox,
                'firstName' => firstName,
                'lastName' => lastName,
                'email' => email,
                'dataHosted' => dataHosted == true,
                'companyName' => companyName,
                'companyTimeZone' => companyTimeZone
            };
            if (archiveStorage != null) {
                payload.put('archiveStorage', archiveStorage);
            }

            // Storage details are only sent at registration: the customer's own SQL Server
            // registers through /api/v2, scArch-hosted storage through /api/v1.
            String registrationCredential = archiveStorage != null
                ? ArchiveService.CUSTOMER_STORAGE_NAMED_CREDENTIAL
                : namedCredential;
            HttpRequest request = new HttpRequest();
            request.setEndpoint('callout:' + registrationCredential + '/init/scArchRegistration');
            request.setMethod('POST');
            request.setHeader('Content-Type', 'application/json');
            request.setBody(JSON.serialize(payload));

            Http http = new Http();
            HttpResponse response = ArchiveService.send(http, request);

            if (response.getStatusCode() < 200 || response.getStatusCode() >= 300) {
                throw new AuraHandledException('Registration call failed with status ' + response.getStatusCode());
            }

            Map<String, Object> responseBody = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());

            if (responseBody == null || !responseBody.containsKey('code')) {
                throw new AuraHandledException('Invalid response from registration API.');
            }

            String code = (String) responseBody.get('code');
            String message = (String) responseBody.get('message');
            Object dataObj = responseBody.get('data');

            if (code == null || code != '0' || dataObj == null) {
                String errMsg = message != null && message.length() > 0 ? message : 'Registration failed: ' + code;
                throw new AuraHandledException(errMsg);
            }

            Map<String, Object> data = (Map<String, Object>) dataObj;
            String userId = null;
            String password = null;
            if (data.containsKey('credentials') && data.get('credentials') instanceof Map<String, Object>) {
                Map<String, Object> credentials = (Map<String, Object>) data.get('credentials');
                userId = credentials.containsKey('userId') ? String.valueOf(credentials.get('userId')) : null;
                password = credentials.containsKey('password') ? String.valueOf(credentials.get('password')) : null;
            } else {
                userId = data.containsKey('userId') ? String.valueOf(data.get('userId')) : null;
                password = data.containsKey('password') ? String.valueOf(data.get('password')) : null;
            }
            String productKey = null;
            if (data.containsKey('productKey')) {
                productKey = String.valueOf(data.get('productKey'));
            } else if (data.containsKey('licenseKey')) {
                productKey = String.valueOf(data.get('licenseKey'));
            } else if (data.containsKey('key')) {
                productKey = String.valueOf(data.get('key'));
            } else if (data.containsKey('product_key')) {
                productKey = String.valueOf(data.get('product_key'));
            }
            String instanceId = data.containsKey('instanceId') ? (String) data.get('instanceId') : '';
            String expiryDate = data.containsKey('expiryDate')
                ? (String) data.get('expiryDate')
                : data.containsKey('validUntil')
                    ? (String) data.get('validUntil')
                    : data.containsKey('valid_until')
                        ? (String) data.get('valid_until')
                        : null;

            if (mainSetting == null) {
                mainSetting = new Admin_Config__c(Name = 'Default');
            }

            if (productKey != null && productKey.length() > 0) {
                mainSetting.Product_Key__c = productKey;
            } else if (mainSetting.Product_Key__c == null) {
                mainSetting.Product_Key__c = '';
            }
            if (userId != null) {
                mainSetting.Registered_User_Id__c = userId;
            }
            if (password != null) {
                mainSetting.Registered_Password__c = password;
            }
            mainSetting.Registration_Status__c = 'Registered';
            // Keep the customer database details for display; the password stays on the scArch server.
            if (archiveStorage != null) {
                mainSetting.DB_Host__c = (String) archiveStorage.get('host');
                mainSetting.DB_Port__c = String.valueOf(archiveStorage.get('port'));
                mainSetting.DB_Name__c = (String) archiveStorage.get('database');
                mainSetting.DB_User__c = (String) archiveStorage.get('username');
            }
            if (expiryDate != null) {
                mainSetting.Subscription_Expiry__c = expiryDate;
            }
            upsert mainSetting;

            Map<String, Object> result = new Map<String, Object>();
            result.put('status', 'success');
            result.put('registrationStatus', 'Registered');
            result.put('productKey', productKey != null ? productKey : mainSetting.Product_Key__c);
            result.put('instanceId', instanceId);
            result.put('message', message != null && message.length() > 0 ? message : 'Organization registered successfully.');
            if (expiryDate != null) {
                result.put('expiryDate', expiryDate);
            }
            return result;

        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            System.debug('Error during registration: ' + e.getMessage());
            throw new AuraHandledException('An error occurred during registration: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static Map<String, Object> registerInstance(String runtimeKey, String runtimeToken, String apiVersion) {
        AccessControl.requireAdmin();
        try {
            Organization org = [SELECT Id, IsSandbox, Name FROM Organization LIMIT 1];
            Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');
            String namedCredential = ArchiveService.getDefaultNamedCredential();

            if (String.isBlank(namedCredential)) {
                throw new AuraHandledException('Named Credential must be configured before instance registration.');
            }

            if (String.isBlank(runtimeKey)) {
                runtimeKey = mainSetting != null ? String.valueOf(mainSetting.get('Client_ID__c')) : null;
            }
            if (String.isBlank(runtimeToken)) {
                runtimeToken = mainSetting != null ? mainSetting.Client_Secret__c : null;
            }
            if (String.isBlank(runtimeKey) || String.isBlank(runtimeToken)) {
                throw new AuraHandledException('Client ID and Client Secret are required for instance registration.');
            }

            if (mainSetting == null) {
                mainSetting = new Admin_Config__c(Name = 'Default');
            }
            mainSetting.put('Client_ID__c', runtimeKey);
            mainSetting.Client_Secret__c = runtimeToken;

            String accessToken = ArchiveService.getOdooAccessToken(
                namedCredential,
                mainSetting != null ? mainSetting.Registered_User_Id__c : null,
                mainSetting != null ? mainSetting.Registered_Password__c : null
            );

            Map<String, Object> payload = new Map<String, Object>{
                'orgId' => org.Id,
                'environment' => org.IsSandbox ? 'sandbox' : 'production',
                'orgDomain' => Url.getOrgDomainUrl().toExternalForm(),
                'apiVersion' => String.isBlank(apiVersion) ? '64.0' : apiVersion,
                'runtimeKey' => runtimeKey,
                'runtimeToken' => runtimeToken
            };

            String normalizedCredential = namedCredential.trim();
            String baseEndpoint = 'callout:' + normalizedCredential;
            if (baseEndpoint.endsWith('/')) {
                baseEndpoint = baseEndpoint.substring(0, baseEndpoint.length() - 1);
            }

            String endpointUrl = baseEndpoint + '/instances/scArchClientDetails';

            HttpRequest request = new HttpRequest();
            request.setEndpoint(endpointUrl);
            request.setMethod('POST');
            request.setHeader('Content-Type', 'application/json');
            request.setHeader('Authorization', 'Bearer ' + accessToken);
            request.setBody(JSON.serialize(payload));


            Http http = new Http();
            HttpResponse response = ArchiveService.send(http, request);

            System.debug('ScArch registerInstance response status: ' + response.getStatusCode());

            if (response.getStatusCode() < 200 || response.getStatusCode() >= 300) {
                throw new AuraHandledException('Instance registration call failed with status ' + response.getStatusCode());
            }

            Map<String, Object> responseBody = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
            if (responseBody == null || !responseBody.containsKey('code')) {
                throw new AuraHandledException('Invalid response from instance registration API.');
            }

            String code = responseBody.containsKey('code') ? String.valueOf(responseBody.get('code')) : null;
            String message = responseBody.containsKey('message') ? String.valueOf(responseBody.get('message')) : null;
            Object dataObj = responseBody.get('data');

            if (code == null || code != '0' || dataObj == null) {
                String errMsg = message != null && message.length() > 0 ? message : 'Instance registration failed.';
                throw new AuraHandledException(errMsg);
            }

            Map<String, Object> data = (Map<String, Object>) dataObj;
            upsert mainSetting;

            Map<String, Object> result = new Map<String, Object>();
            result.put('status', 'success');
            result.put('message', message != null && message.length() > 0 ? message : 'Instance registered successfully.');
            result.put('instanceId', data.containsKey('instanceId') ? String.valueOf(data.get('instanceId')) : null);
            result.put('orgId', data.containsKey('orgId') ? String.valueOf(data.get('orgId')) : org.Id);
            result.put('environment', data.containsKey('environment') ? String.valueOf(data.get('environment')) : (org.IsSandbox ? 'sandbox' : 'production'));
            result.put('registrationStatus', data.containsKey('status') ? String.valueOf(data.get('status')) : 'active');

            return result;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            System.debug('Error during instance registration: ' + e.getMessage());
            throw new AuraHandledException('An error occurred during instance registration: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static Map<String, Object> renewSubscription(String productKey) {
        AccessControl.requireAdmin();
        try {
            if (String.isBlank(productKey)) {
                throw new AuraHandledException('Product key is required for renewal.');
            }

            Organization org = [SELECT Id FROM Organization LIMIT 1];
            Admin_Config__c mainSetting = Admin_Config__c.getInstance('Default');
            String namedCredential = ArchiveService.getDefaultNamedCredential();

            if (String.isBlank(namedCredential)) {
                throw new AuraHandledException('Named Credential must be configured before subscription renewal.');
            }

            Map<String, Object> payload = new Map<String, Object>{
                'orgId' => org.Id,
                'productKey' => productKey
            };

            HttpRequest request = new HttpRequest();
            request.setEndpoint('callout:' + namedCredential + '/init/scArchValidateKey');
            request.setMethod('POST');
            request.setHeader('Content-Type', 'application/json');
            request.setBody(JSON.serialize(payload));

            Http http = new Http();
            HttpResponse response = ArchiveService.send(http, request);

            if (response.getStatusCode() < 200 || response.getStatusCode() >= 300) {
                throw new AuraHandledException('Key validation failed with status ' + response.getStatusCode());
            }

            Map<String, Object> responseBody = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());

            if (responseBody == null || !responseBody.containsKey('code')) {
                throw new AuraHandledException('Invalid response from key validation.');
            }

            Object codeObj = responseBody.get('code');
            String code = codeObj == null ? null : String.valueOf(codeObj);
            Object messageObj = responseBody.get('message');
            String message = messageObj == null ? null : String.valueOf(messageObj);
            Object dataObj = responseBody.get('data');

            if (code == null || code != '0' || dataObj == null) {
                throw new AuraHandledException((message == null || message.length() == 0) ? 'Invalid or expired Product Key.' : message);
            }

            Map<String, Object> data = (Map<String, Object>) dataObj;

            if (mainSetting == null) {
                mainSetting = new Admin_Config__c(Name = 'Default');
            }

            mainSetting.Product_Key__c = productKey;
            String expiryDate = data.containsKey('expiryDate')
                ? String.valueOf(data.get('expiryDate'))
                : data.containsKey('validUntil')
                    ? String.valueOf(data.get('validUntil'))
                    : data.containsKey('valid_until')
                        ? String.valueOf(data.get('valid_until'))
                        : null;
            if (expiryDate != null) {
                mainSetting.Subscription_Expiry__c = expiryDate;
            }
            upsert mainSetting;

            Map<String, Object> result = new Map<String, Object>();
            result.put('status', 'success');
            result.put('productKey', productKey);
            result.put('licenseStatus', data.containsKey('licenseStatus') ? String.valueOf(data.get('licenseStatus')) : 'Active');
            result.put('message', 'Subscription renewed successfully.');
            if (expiryDate != null) {
                result.put('expiryDate', expiryDate);
                result.put('validUntil', expiryDate);
                result.put('subscriptionExpiry', expiryDate);
            }
            return result;

        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            System.debug('Error during subscription renewal: ' + e.getMessage());
            throw new AuraHandledException('An error occurred during subscription renewal: ' + e.getMessage());
        }
    }

    @TestVisible
    private static final Set<String> SUPPORTED_ENGINES = new Set<String>{ 'mssql' };
    @TestVisible
    private static final Set<String> SUPPORTED_AUTHENTICATION = new Set<String>{ 'sql_password' };

    /**
     * Validates the customer database details and returns the archiveStorage
     * object exactly as the registration API expects it.
     */
    @TestVisible
    private static Map<String, Object> buildArchiveStorage(String archiveStorageJson) {
        if (String.isBlank(archiveStorageJson)) {
            throw new AuraHandledException('Database details are required when data is stored in your own database.');
        }
        Map<String, Object> input;
        try {
            input = (Map<String, Object>) JSON.deserializeUntyped(archiveStorageJson);
        } catch (Exception e) {
            throw new AuraHandledException('Database details could not be read.');
        }

        String engine = trimmedValue(input, 'engine');
        String host = trimmedValue(input, 'host');
        String database = trimmedValue(input, 'database');
        String authentication = trimmedValue(input, 'authentication');
        String username = trimmedValue(input, 'username');
        Object passwordValue = input.get('password');
        String password = passwordValue == null ? null : String.valueOf(passwordValue);

        List<String> missing = new List<String>();
        if (String.isBlank(engine)) missing.add('Database engine');
        if (String.isBlank(host)) missing.add('Host');
        if (input.get('port') == null || String.isBlank(String.valueOf(input.get('port')))) missing.add('Port');
        if (String.isBlank(database)) missing.add('Database name');
        if (String.isBlank(authentication)) missing.add('Authentication');
        if (String.isBlank(username)) missing.add('Username');
        if (String.isBlank(password)) missing.add('Password');
        if (!missing.isEmpty()) {
            throw new AuraHandledException('Please fill in: ' + String.join(missing, ', ') + '.');
        }

        if (!SUPPORTED_ENGINES.contains(engine)) {
            throw new AuraHandledException('Unsupported database engine: ' + engine + '.');
        }
        if (!SUPPORTED_AUTHENTICATION.contains(authentication)) {
            throw new AuraHandledException('Unsupported authentication type: ' + authentication + '.');
        }

        Integer port;
        try {
            port = Integer.valueOf(String.valueOf(input.get('port')).trim());
        } catch (Exception e) {
            port = null;
        }
        if (port == null || port < 1 || port > 65535) {
            throw new AuraHandledException('Port must be a number between 1 and 65535.');
        }

        return new Map<String, Object>{
            'engine' => engine,
            'host' => host,
            'port' => port,
            'database' => database,
            'authentication' => authentication,
            'username' => username,
            'password' => password
        };
    }

    private static String trimmedValue(Map<String, Object> input, String key) {
        Object value = input.get(key);
        return value == null ? null : String.valueOf(value).trim();
    }

    private static String firstValue(Map<String, Object> config, String primaryKey, String fallbackKey) {
        Object value = config.containsKey(primaryKey) ? config.get(primaryKey) : config.get(fallbackKey);
        return value == null ? null : String.valueOf(value);
    }
}
