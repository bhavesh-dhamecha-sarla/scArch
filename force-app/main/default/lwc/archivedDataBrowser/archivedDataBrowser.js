import { LightningElement, wire } from 'lwc';
import getConfigObjectOptions from '@salesforce/apex/ArchivedDataController.getConfigObjectOptions';

// Archived Data tab: pick an archived object, then show its archived records.
export default class ArchivedDataBrowser extends LightningElement {
    objectOptions = [];
    selectedObject;
    errorMessage;
    isLoaded = false;

    @wire(getConfigObjectOptions)
    wiredOptions({ data, error }) {
        if (data) {
            this.objectOptions = data.map((option) => ({ label: option.label, value: option.value }));
            if (!this.selectedObject && this.objectOptions.length) {
                this.selectedObject = this.objectOptions[0].value;
            }
            this.errorMessage = undefined;
            this.isLoaded = true;
        } else if (error) {
            this.errorMessage = (error.body && error.body.message) || 'Archived objects could not be loaded.';
            this.isLoaded = true;
        }
    }

    get hasObjects() {
        return this.objectOptions.length > 0;
    }

    get showEmptyState() {
        return this.isLoaded && !this.errorMessage && !this.hasObjects;
    }

    // One-item list keyed by object name, so the table is rebuilt (and reloads) when the object changes.
    get tables() {
        return this.selectedObject
            ? [{ key: this.selectedObject, objectName: this.selectedObject, title: 'Archived ' + this.selectedObject }]
            : [];
    }

    handleObjectChange(event) {
        this.selectedObject = event.detail.value;
    }
}
